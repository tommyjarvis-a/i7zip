import Foundation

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

    /// Validate a listing (or the selected subset). Symlinks whose target is
    /// known (tar, some zips) are resolved; links without a reported target
    /// (7z) are verified after extraction instead (`verifyTree`).
    public static func validate(_ entries: [ArchiveEntry]) -> [UnsafeEntry] {
        var issues: [UnsafeEntry] = []
        for e in entries {
            if let r = check(path: e.path) {
                issues.append(UnsafeEntry(path: e.path, reason: r)); continue
            }
            if e.isSymlink, let t = e.symlinkTarget, resolveLink(entryPath: e.path, target: t) == nil {
                issues.append(UnsafeEntry(path: e.path, reason: .symlinkEscapes))
            }
            if let h = e.hardLinkTarget, check(path: h) != nil {
                issues.append(UnsafeEntry(path: e.path, reason: .hardLinkEscapes))
            }
        }
        return issues
    }

    /// Walk an extracted tree without following links. Any symlink whose
    /// target (resolved against its own directory) lands outside `root`
    /// is reported. Returns relative paths of offending links.
    public static func verifyTree(root: URL) -> [UnsafeEntry] {
        let fm = FileManager.default
        let rootPath = root.standardizedFileURL.path
        var issues: [UnsafeEntry] = []
        func walk(_ dir: String, rel: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names {
                let full = (dir as NSString).appendingPathComponent(name)
                let relPath = rel.isEmpty ? name : rel + "/" + name
                guard let attrs = try? fm.attributesOfItem(atPath: full), let type = attrs[.type] as? FileAttributeType else { continue }
                if type == .typeSymbolicLink {
                    let target = (try? fm.destinationOfSymbolicLink(atPath: full)) ?? "/"
                    if resolveLink(entryPath: relPath, target: target) == nil {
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
