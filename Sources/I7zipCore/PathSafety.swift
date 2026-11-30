import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Why an archive entry is unsafe to extract.
public enum UnsafeReason: String, Sendable, Equatable {
    case absolutePath = "absolute path"
    case parentTraversal = "'..' path component"
    case emptyPath = "empty path"
    case invalidCharacter = "invalid character"
    case symlinkEscapes = "symbolic link points outside the destination"
    case hardLinkEscapes = "hard link points outside the destination"
}

public struct UnsafeEntry: Sendable, Equatable {
    public var path: String
    public var reason: UnsafeReason
}

/// Path-safety checks performed *before* extraction (on the listing) and
/// *after* extraction (on the staging directory).
public enum PathSafety {
    /// Split an archive path into components, treating both "/" and "\" as
    /// separators (Windows-made zips can carry backslashes).
    public static func components(of path: String) -> [String] {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init).filter { $0 != "." && !$0.isEmpty }
    }

    /// Check one entry path. Returns nil if safe.
    public static func check(path: String) -> UnsafeReason? {
        if path.contains("\u{0}") { return .invalidCharacter }
        if path.hasPrefix("/") || path.hasPrefix("\\") { return .absolutePath }
        // Windows drive letter ("C:\x", "C:/x") or UNC
        if path.count >= 2, Array(path)[1] == ":", Array(path)[0].isLetter { return .absolutePath }
        let comps = components(of: path)
        if comps.isEmpty { return .emptyPath }
        if comps.contains("..") { return .parentTraversal }
        return nil
    }

    /// Resolve a link target relative to the link's own directory (both
    /// archive-relative) and return the normalized archive-relative path, or
    /// nil if it leaves the archive root or is absolute.
    public static func resolveLink(entryPath: String, target: String) -> [String]? {
        if target.hasPrefix("/") || target.hasPrefix("\\") { return nil }
        if target.count >= 2, Array(target)[1] == ":", Array(target)[0].isLetter { return nil }
        var stack = components(of: entryPath)
        guard !stack.isEmpty else { return nil }
        stack.removeLast() // the link's parent directory
        for c in components(of: target) {
            if c == ".." {
                if stack.isEmpty { return nil }
                stack.removeLast()
            } else {
                stack.append(c)
            }
        }
        return stack
    }

    /// Resolve a path the way the filesystem would, expanding the archive's own
    /// symlinks (`links`: normalized path → target) along the way, so chains such
    /// as L1→".", L2→"L1/..", L3→"L2/.." are caught. Starts from `start`
    /// components; returns nil if the result leaves the root or is absolute.
    public static func resolveChained(start: [String], target: String, links: [String: String]) -> [String]? {
        if target.hasPrefix("/") || target.hasPrefix("\\") { return nil }
        if target.count >= 2, Array(target)[1] == ":", Array(target)[0].isLetter { return nil }
        var stack = start
        var queue = components(of: target)
        var expansions = 0
        while !queue.isEmpty {
            let c = queue.removeFirst()
            if c == ".." {
                if stack.isEmpty { return nil }
                stack.removeLast()
                continue
            }
            stack.append(c)
            if let t = links[stack.joined(separator: "/")] {
                expansions += 1
                if expansions > 40 { return nil } // loop
                if t.hasPrefix("/") || t.hasPrefix("\\") { return nil }
                if t.count >= 2, Array(t)[1] == ":", Array(t)[0].isLetter { return nil }
                stack.removeLast()
                queue = components(of: t) + queue
            }
        }
        return stack
    }

    /// Entry paths that occur more than once, compared case-insensitively
    /// (macOS volumes usually are). Directories repeated as folders are fine.
    public static func duplicatePaths(_ entries: [ArchiveEntry]) -> [String] {
        var seen: [String: Bool] = [:] // folded path → isDirectory
        var dups: [String] = []
        for e in entries {
            let key = components(of: e.path).joined(separator: "/").lowercased()
            guard !key.isEmpty else { continue }
            if let wasDir = seen[key] {
                if !(wasDir && e.isDirectory) { dups.append(e.path) }
            } else {
                seen[key] = e.isDirectory
            }
        }
        return dups
    }

    /// Validate a listing (or the selected subset). Symlinks whose target is
    /// known (tar, some zips) are resolved; links without a reported target
    /// (7z) are verified after extraction instead (`verifyTree`).
    public static func validate(_ entries: [ArchiveEntry]) -> [UnsafeEntry] {
        var issues: [UnsafeEntry] = []
        var links: [String: String] = [:]
        for e in entries where e.isSymlink {
            if let t = e.symlinkTarget { links[components(of: e.path).joined(separator: "/")] = t }
        }
        for e in entries {
            if let r = check(path: e.path) {
                issues.append(UnsafeEntry(path: e.path, reason: r)); continue
            }
            let comps = components(of: e.path)
            if e.isSymlink, let t = e.symlinkTarget,
               resolveLink(entryPath: e.path, target: t) == nil || resolveChained(start: Array(comps.dropLast()), target: t, links: links) == nil {
                issues.append(UnsafeEntry(path: e.path, reason: .symlinkEscapes))
            } else if comps.count > 1, resolveChained(start: [], target: comps.dropLast().joined(separator: "/"), links: links) == nil {
                // The entry would be written through a link chain that leaves the destination.
                issues.append(UnsafeEntry(path: e.path, reason: .symlinkEscapes))
            }
            if let h = e.hardLinkTarget, check(path: h) != nil {
                issues.append(UnsafeEntry(path: e.path, reason: .hardLinkEscapes))
            }
        }
        return issues
    }

    /// The canonical path (all symlinks resolved), or nil if it doesn't exist.
    static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// Walk an extracted tree without following links. Any symlink whose
    /// target lands outside `root` is reported: lexically (against its own
    /// directory) and, when it resolves, by the real filesystem path, which
    /// follows link chains. Returns relative paths of offending links.
    public static func verifyTree(root: URL) -> [UnsafeEntry] {
        let fm = FileManager.default
        let rootPath = root.standardizedFileURL.path
        let realRoot = realPath(rootPath) ?? rootPath
        var issues: [UnsafeEntry] = []
        func walk(_ dir: String, rel: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names {
                let full = (dir as NSString).appendingPathComponent(name)
                let relPath = rel.isEmpty ? name : rel + "/" + name
                guard let attrs = try? fm.attributesOfItem(atPath: full), let type = attrs[.type] as? FileAttributeType else { continue }
                if type == .typeSymbolicLink {
                    let target = (try? fm.destinationOfSymbolicLink(atPath: full)) ?? "/"
                    var escapes = resolveLink(entryPath: relPath, target: target) == nil
                    if !escapes, let real = realPath(full) {
                        escapes = !(real == realRoot || real.hasPrefix(realRoot.hasSuffix("/") ? realRoot : realRoot + "/"))
                    }
                    if escapes {
                        issues.append(UnsafeEntry(path: relPath, reason: .symlinkEscapes))
                    }
                } else if type == .typeDirectory {
                    walk(full, rel: relPath)
                }
            }
        }
        walk(rootPath, rel: "")
        return issues
    }

    /// True if `child` is `root` or inside it (lexically, after standardizing).
    public static func isInside(_ child: URL, root: URL) -> Bool {
        let c = child.standardizedFileURL.path
        let r = root.standardizedFileURL.path
        return c == r || c.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// "name.ext" → "name 2.ext", "name 3.ext", … until unused.
    public static func uniqueName(for url: URL, fileManager fm: FileManager = .default) -> URL {
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        // Keep compound extensions like ".tar.gz" and ".7z.001" together.
        var base = name
        var ext = ""
        let compound = [".tar.gz", ".tar.xz", ".tar.bz2"]
        if let c = compound.first(where: { name.lowercased().hasSuffix($0) }) {
            base = String(name.dropLast(c.count)); ext = String(name.suffix(c.count))
        } else if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            base = String(name[..<dot]); ext = String(name[dot...])
        }
        var n = 2
        while true {
            let candidate = dir.appendingPathComponent("\(base) \(n)\(ext)")
            if !fm.fileExists(atPath: candidate.path) && (try? fm.destinationOfSymbolicLink(atPath: candidate.path)) == nil { return candidate }
            n += 1
        }
    }

    /// Reject archive names the user types (no separators, not "." / "..").
    public static func isValidFileName(_ name: String) -> Bool {
        let t = name.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && t != "." && t != ".." && !t.contains("/") && !t.contains("\u{0}") && !t.hasPrefix(".")
    }
}
