import Foundation

/// Formats i7zip can *create*. Everything 7zz can read is openable (see `FormatTable`).
public enum CreateFormat: String, CaseIterable, Identifiable, Sendable {
    case sevenZ = "7z"
    case zip
    case tar
    case gz
    case xz

    public var id: String { rawValue }

    /// Value for the 7zz `-t` switch.
    public var typeSwitch: String {
        switch self {
        case .sevenZ: return "7z"
        case .zip: return "zip"
        case .tar: return "tar"
        case .gz: return "gzip"
        case .xz: return "xz"
        }
    }

    /// File extension (without dot) for the archive.
    public var fileExtension: String { rawValue }

    public var displayName: String {
        switch self {
        case .sevenZ: return "7z"
        case .zip: return "zip"
        case .tar: return "tar"
        case .gz: return "gz"
        case .xz: return "xz"
        }
    }

    /// gzip and xz are stream compressors: they wrap exactly one regular file.
    public var singleFileOnly: Bool { self == .gz || self == .xz }
    /// AES-256 password protection (7z: 7zAES; zip: -mem=AES256).
    public var supportsPassword: Bool { self == .sevenZ || self == .zip }
    /// Header (file name) encryption: 7z only.
    public var supportsEncryptedNames: Bool { self == .sevenZ }
    /// tar has no compression; the level slider is ignored.
    public var supportsLevel: Bool { self != .tar }
    public var supportsVolumes: Bool { true }
}

/// 7-Zip compression levels exposed by the slider: Store → Ultra (0/1/3/5/7/9).
public enum CompressionLevel: Int, CaseIterable, Identifiable, Sendable {
    case store = 0, fastest = 1, fast = 3, normal = 5, maximum = 7, ultra = 9
    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .store: return "Store"
        case .fastest: return "Fastest"
        case .fast: return "Fast"
        case .normal: return "Normal"
        case .maximum: return "Max"
        case .ultra: return "Ultra"
        }
    }
    /// Slider position 0...5
    public var index: Int { CompressionLevel.allCases.firstIndex(of: self)! }
    public static func fromIndex(_ i: Int) -> CompressionLevel {
        let all = CompressionLevel.allCases
        return all[max(0, min(all.count - 1, i))]
    }
}

/// Split-into-volumes choices.
public enum VolumeSize: Hashable, Sendable {
    case none
    case mb100
    case mb700
    case fat32
    case custom(megabytes: Int)

    public static let presets: [VolumeSize] = [.none, .mb100, .mb700, .fat32]

    public var label: String {
        switch self {
        case .none: return "None"
        case .mb100: return "100 MB"
        case .mb700: return "700 MB"
        case .fat32: return "4 GB (FAT32)"
        case .custom(let mb): return "\(mb) MB"
        }
    }

    /// Value for the 7zz `-v` switch, or nil for no splitting.
    public var switchValue: String? {
        switch self {
        case .none: return nil
        case .mb100: return "100m"
        case .mb700: return "700m"
        // FAT32 max file size is 4 GiB - 1 byte; 4095 MiB stays under it.
        case .fat32: return "4095m"
        case .custom(let mb): return mb > 0 ? "\(mb)m" : nil
        }
    }
}

/// Openable formats. 7zz decides at runtime; this table drives Open panels,
/// drop acceptance and display names. Run `7zz i` to see the full list.
public enum FormatTable {
    /// Lowercased extensions treated as archives (open on drop, not compress).
    public static let openableExtensions: Set<String> = [
        "7z", "zip", "zipx", "rar", "tar", "gz", "tgz", "gzip", "xz", "txz", "bz2", "tbz", "tbz2", "bzip2",
        "iso", "dmg", "cab", "arj", "lzh", "lha", "lzma", "lz", "lz4", "zst", "tzst", "z", "taz", "cpio", "rpm", "deb",
        "wim", "swm", "esd", "xar", "pkg", "img", "vhd", "vhdx", "vmdk", "qcow", "qcow2", "squashfs", "cramfs",
        "chm", "msi", "apfs", "hfs", "hfsx", "udf", "ar", "a", "lib", "001",
    ]

    /// Multi-part names such as "x.tar.gz" that wrap a tar inside a stream compressor.
    public static let compressedTarSuffixes = [".tar.gz", ".tgz", ".tar.xz", ".txz", ".tar.bz2", ".tbz", ".tbz2", ".tar.zst", ".tzst", ".taz", ".tar.z", ".tar.lz", ".tar.lzma"]

    public static func isArchive(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if compressedTarSuffixes.contains(where: { name.hasSuffix($0) }) { return true }
        // Split volumes: name.7z.001, name.zip.001, name.part1.rar
        if name.range(of: #"\.(7z|zip|rar|tar)\.0*1$"#, options: .regularExpression) != nil { return true }
        return openableExtensions.contains(url.pathExtension.lowercased())
    }

    public static func looksLikeCompressedTar(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return compressedTarSuffixes.contains(where: { name.hasSuffix($0) })
    }

    /// Human name for the `Type = …` value 7zz reports.
    public static func displayName(forType type: String) -> String {
        switch type.lowercased() {
        case "7z": return "7-Zip"
        case "zip": return "ZIP"
        case "rar", "rar5": return "RAR"
        case "tar": return "tar"
        case "gzip": return "gzip"
        case "xz": return "xz"
        case "bzip2": return "bzip2"
        case "iso": return "ISO"
        case "dmg": return "Disk Image"
        case "split": return "Split volumes"
        default: return type
        }
    }

    /// Short badge text ("7z", "zip", …) for the status bar.
    public static func badge(forType type: String) -> String {
        switch type.lowercased() {
        case "7z": return "7z"
        case "zip": return "zip"
        case "rar", "rar5": return "rar"
        case "gzip": return "gz"
        case "bzip2": return "bz2"
        default: return type.lowercased()
        }
    }

    /// Formats 7zz can update in place (used by Add on an open archive).
    public static func canUpdate(type: String) -> Bool {
        ["7z", "zip", "tar"].contains(type.lowercased())
    }
}
