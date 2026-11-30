import Foundation

/// One item from `7zz l -slt`.
public struct ArchiveEntry: Hashable, Sendable {
    public var path: String
    public var size: UInt64?
    public var packedSize: UInt64?
    public var modified: Date?
    public var isDirectory: Bool
    public var isSymlink: Bool
    /// Target for symlinks when the format reports it (tar: "Symbolic Link"); nil for 7z/zip.
    public var symlinkTarget: String?
    public var hardLinkTarget: String?
    public var isEncrypted: Bool
    public var method: String?
    public var crc: String?
    /// Every raw `key = value` field, for the Info panel and future use.
    public var fields: [String: String]

    public init(path: String, size: UInt64? = nil, packedSize: UInt64? = nil, modified: Date? = nil,
                isDirectory: Bool = false, isSymlink: Bool = false, symlinkTarget: String? = nil,
                hardLinkTarget: String? = nil, isEncrypted: Bool = false, method: String? = nil,
                crc: String? = nil, fields: [String: String] = [:]) {
        self.path = path; self.size = size; self.packedSize = packedSize; self.modified = modified
        self.isDirectory = isDirectory; self.isSymlink = isSymlink; self.symlinkTarget = symlinkTarget
        self.hardLinkTarget = hardLinkTarget; self.isEncrypted = isEncrypted; self.method = method
        self.crc = crc; self.fields = fields
    }

    public var name: String {
        let comps = PathSafety.components(of: path)
        return comps.last ?? path
    }
}

/// Archive-level properties (the `--` block(s) before `----------`).
public struct ArchiveInfo: Hashable, Sendable {
    /// Innermost archive type (e.g. "7z", "zip", "tar", "Rar5"). For split
    /// volumes the outer "Split" block is kept in `containers`.
    public var type: String
    public var physicalSize: UInt64?
    public var method: String?
    public var solid: Bool?
    public var blocks: Int?
    public var headersEncrypted: Bool
    public var properties: [String: String]
    public var containers: [[String: String]]
    public var errors: [String]

    public init(type: String = "", physicalSize: UInt64? = nil, method: String? = nil, solid: Bool? = nil,
                blocks: Int? = nil, headersEncrypted: Bool = false, properties: [String: String] = [:],
                containers: [[String: String]] = [], errors: [String] = []) {
        self.type = type; self.physicalSize = physicalSize; self.method = method; self.solid = solid
        self.blocks = blocks; self.headersEncrypted = headersEncrypted; self.properties = properties
        self.containers = containers; self.errors = errors
    }
}

public struct ArchiveListing: Sendable {
    public var info: ArchiveInfo
    public var entries: [ArchiveEntry]

    public var anyEncrypted: Bool { info.headersEncrypted || entries.contains { $0.isEncrypted } }
    /// True if the encryption is AES-256 (7zAES or zip AES-256).
    public var isAES256: Bool {
        let m = ([info.method ?? ""] + entries.compactMap { $0.method }).joined(separator: " ")
        return m.contains("7zAES") || m.contains("AES-256")
    }
    public var totalSize: UInt64 { entries.reduce(0) { $0 + ($1.size ?? 0) } }
    public var totalPacked: UInt64 {
        let sum = entries.reduce(0) { $0 + ($1.packedSize ?? 0) }
        if sum == 0, let p = info.physicalSize { return p }
        return sum
    }
    public var fileCount: Int { entries.filter { !$0.isDirectory }.count }
}

public enum SltParser {
    /// Parse the full stdout of `7zz l -slt`.
    public static func parse(_ text: String) -> ArchiveListing {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var headerBlocks: [[String: String]] = []
        var current: [String: String]? = nil
        var entries: [ArchiveEntry] = []
        var entryFields: [String: String] = [:]
        var inEntries = false
        var errors: [String] = []

        func flushEntry() {
            // gzip may store a name; xz, bzip2, zstd, lzma never do, so 7zz prints no
            // "Path =". Name the single stream after the archive ("a.tar.xz" → "a.tar").
            if entryFields["Path"] == nil, let header = headerBlocks.last, let archivePath = header["Path"] {
                entryFields["Path"] = streamName(forArchive: archivePath)
            }
            if let e = makeEntry(entryFields) { entries.append(e) }
            entryFields = [:]
        }

        for raw in lines {
            let line = raw
            if !inEntries {
                if line == "--" || line == "----" {
                    if let c = current { headerBlocks.append(c) }
                    current = [:]
                    continue
                }
                if line.hasPrefix("----------") {
                    if let c = current { headerBlocks.append(c) }
                    current = nil
                    inEntries = true
                    continue
                }
                if current != nil, let (k, v) = keyValue(line) {
                    current![k] = v
                } else if line.hasPrefix("ERROR:") || line.hasPrefix("WARNING:") {
                    errors.append(line)
                }
                continue
            }
            // Entries section
            if line.isEmpty {
                if !entryFields.isEmpty { flushEntry() }
                continue
            }
            if let (k, v) = keyValue(line) {
                if k == "Path", entryFields["Path"] != nil { flushEntry() }
                entryFields[k] = v
            } else if line.hasPrefix("ERROR:") || line.hasPrefix("WARNING:") || line.hasPrefix("Errors:") || line.hasPrefix("Warnings:") {
                errors.append(line)
            }
        }
        if !inEntries, let c = current { headerBlocks.append(c) }
        if !entryFields.isEmpty { flushEntry() }

        var info = ArchiveInfo()
        if let last = headerBlocks.last {
            info.properties = last
            info.type = last["Type"] ?? ""
            info.physicalSize = last["Physical Size"].flatMap { UInt64($0) }
            info.method = last["Method"]
            if let s = last["Solid"] { info.solid = (s == "+") }
            info.blocks = last["Blocks"].flatMap { Int($0) }
            // 7zz has no explicit header-encryption flag; the session sets
            // headersEncrypted when listing itself needed a password.
            info.containers = Array(headerBlocks.dropLast())
            if let e = last["Errors"] ?? last["ERRORS"] { errors.append(e) }
        }
        info.errors = errors
        return ArchiveListing(info: info, entries: entries)
    }

    /// The name of the data inside a single-stream compressed file:
    /// "a.tar.xz" → "a.tar", "a.txz"/"a.tbz2"/"a.tgz" → "a.tar", "report.pdf.xz" → "report.pdf", "x.bz2" → "x".
    public static func streamName(forArchive archivePath: String) -> String {
        let name = (archivePath.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        let lower = name.lowercased()
        for short in [".tgz", ".txz", ".tbz2", ".tbz", ".tzst", ".taz", ".tlz"] where lower.hasSuffix(short) && name.count > short.count {
            return String(name.dropLast(short.count)) + ".tar"
        }
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }

    static func keyValue(_ line: String) -> (String, String)? {
        guard let r = line.range(of: " = ") else {
            // "CRC = " with empty value ends with " =" after trimming in some builds
            if line.hasSuffix(" =") { return (String(line.dropLast(2)), "") }
            return nil
        }
        let k = String(line[line.startIndex..<r.lowerBound])
        let v = String(line[r.upperBound...])
        if k.isEmpty || k.contains("  ") { return nil }
        return (k, v)
    }

    static func makeEntry(_ f: [String: String]) -> ArchiveEntry? {
        guard let path = f["Path"] else { return nil }
        let attrs = f["Attributes"] ?? ""
        let mode = f["Mode"] ?? unixMode(fromAttributes: attrs)
        var isDir = false
        if let folder = f["Folder"], folder == "+" { isDir = true }
        if attrs.split(separator: " ").first.map({ $0.contains("D") }) == true { isDir = true }
        if mode.hasPrefix("d") { isDir = true }
        let link = (f["Symbolic Link"] ?? "").isEmpty ? nil : f["Symbolic Link"]
        let isLink = mode.hasPrefix("l") || link != nil
        let hard = (f["Hard Link"] ?? "").isEmpty ? nil : f["Hard Link"]
        return ArchiveEntry(
            path: path,
            size: f["Size"].flatMap { UInt64($0) },
            packedSize: f["Packed Size"].flatMap { UInt64($0) },
            modified: f["Modified"].flatMap { parseDate($0) },
            isDirectory: isDir && !isLink,
            isSymlink: isLink,
            symlinkTarget: link,
            hardLinkTarget: hard,
            isEncrypted: f["Encrypted"] == "+",
            method: (f["Method"] ?? "").isEmpty ? nil : f["Method"],
            crc: (f["CRC"] ?? "").isEmpty ? nil : f["CRC"],
            fields: f)
    }

    /// "A lrwxrwxrwx" → "lrwxrwxrwx"; "D drwxr-xr-x" → "drwxr-xr-x"; "A" → "".
    static func unixMode(fromAttributes attrs: String) -> String {
        let parts = attrs.split(separator: " ")
        for p in parts.dropFirst() where p.count == 10 { return String(p) }
        if parts.count == 1, parts[0].count == 10, "-dlcbps".contains(parts[0].first!) { return String(parts[0]) }
        return ""
    }

    /// 7zz prints local time: "2026-11-29 20:03:25.5100249" or "2026-11-29 20:03:25".
    public static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count >= 19 else { return nil }
        let chars = Array(t)
        func num(_ a: Int, _ b: Int) -> Int? { Int(String(chars[a..<b])) }
        guard let y = num(0, 4), let mo = num(5, 7), let d = num(8, 10),
              let h = num(11, 13), let mi = num(14, 16), let se = num(17, 19) else { return nil }
        var frac = 0.0
        if chars.count > 20, chars[19] == "." { frac = Double("0." + String(chars[20...])) ?? 0 }
        var comps = DateComponents()
        comps.year = y; comps.month = mo; comps.day = d; comps.hour = h; comps.minute = mi; comps.second = se
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        guard let date = cal.date(from: comps) else { return nil }
        return date.addingTimeInterval(frac)
    }
}
