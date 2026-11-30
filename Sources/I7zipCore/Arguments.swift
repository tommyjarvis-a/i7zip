import Foundation

/// Options for creating an archive (the Create Archive sheet).
public struct CreateOptions: Sendable, Equatable {
    public var name: String
    public var format: CreateFormat
    public var level: CompressionLevel
    public var password: String?
    public var encryptFileNames: Bool
    public var volumes: VolumeSize

    public init(name: String, format: CreateFormat = .sevenZ, level: CompressionLevel = .normal,
                password: String? = nil, encryptFileNames: Bool = true, volumes: VolumeSize = .none) {
        self.name = name; self.format = format; self.level = level; self.password = password
        self.encryptFileNames = encryptFileNames; self.volumes = volumes
    }

    public var hasPassword: Bool { !(password ?? "").isEmpty }

    /// Default archive name for the Create sheet. gzip/xz wrap one file and xz
    /// stores no name, so they keep the file's extension ("report.pdf" →
    /// "report.pdf.xz"); other formats drop it ("report.7z"). Folders keep their name.
    public static func defaultName(forItems items: [URL], isDirectory: Bool, format: CreateFormat) -> String {
        guard items.count == 1, let first = items.first else { return "Archive" }
        var name = (isDirectory || format.singleFileOnly) ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        if name.hasPrefix(".") { name = String(name.drop(while: { $0 == "." })) }
        return name.isEmpty ? "Archive" : name
    }
    /// Effective: only 7z with a password can encrypt names.
    public var effectiveEncryptNames: Bool { format.supportsEncryptedNames && hasPassword && encryptFileNames }
    public var fileName: String { "\(name).\(format.fileExtension)" }

    /// A user-facing problem with these options, or nil if they are valid.
    /// (7-Zip only accepts ASCII passwords for zip; 7z takes any Unicode.)
    public var validationMessage: String? {
        if !PathSafety.isValidFileName(name) { return "Enter a valid archive name." }
        if hasPassword {
            if !format.supportsPassword { return "\(format.displayName) archives can't be password protected." }
            let pw = password ?? ""
            if pw.contains("\n") || pw.contains("\r") { return "Passwords can't contain line breaks." }
            if format == .zip && !pw.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) {
                return "ZIP passwords can only use plain ASCII letters, digits and symbols. Choose 7z to use other characters."
            }
        }
        if case .custom(let mb) = volumes, mb <= 0 { return "Enter a volume size in MB." }
        return nil
    }
}

/// Builds 7zz argument vectors. Passwords are never placed in argv: when a
/// password is needed, `-p` (create/update) or nothing (read operations)
/// makes 7zz prompt, and `SevenZip.run` answers the prompt over stdin.
public enum ArgumentBuilder {
    static let common = ["-sccUTF-8"]
    static let progress = ["-bsp1", "-bso0", "-bse2"]

    public static func list(archive: String) -> [String] {
        ["l", "-slt"] + common + ["--", archive]
    }

    public static func test(archive: String) -> [String] {
        ["t"] + progress + common + ["--", archive]
    }

    /// Extract into `output` (the staging directory). `items` limits the
    /// extraction to those archive paths (folders include their contents).
    public static func extract(archive: String, output: String, items: [String] = []) -> [String] {
        // -aou: never overwrite inside staging; a duplicate name gets "_1" (staging starts empty).
        ["x", "-o" + output, "-y", "-aou", "-spd"] + progress + common + ["--", archive] + items
    }

    /// `exclude`: names left out wherever they occur (`-xr!name`; literal, since -spd turns wildcards off).
    public static func create(output: String, items: [String], options: CreateOptions, exclude: [String] = []) -> [String] {
        var a = ["a", "-t" + options.format.typeSwitch]
        if options.format.supportsLevel { a.append("-mx=\(options.level.rawValue)") }
        if options.format.supportsPassword && options.hasPassword {
            if options.format == .sevenZ { a.append(options.effectiveEncryptNames ? "-mhe=on" : "-mhe=off") }
            if options.format == .zip { a.append("-mem=AES256") }
            a.append("-p") // value comes from stdin
        }
        if let v = options.volumes.switchValue { a.append("-v" + v) }
        if !options.format.singleFileOnly { a.append("-snl") } // store symlinks as links, never follow them
        a += exclude.map { "-xr!" + $0 }
        a += ["-spd"] + progress + common + ["--", output] + items
        return a
    }

    /// Add items to the root of an existing archive.
    public static func add(archive: String, items: [String], type: String, password: String?, headersEncrypted: Bool) -> [String] {
        var a = ["a", "-snl", "-spd"]
        if let p = password, !p.isEmpty {
            if type.lowercased() == "7z" { a.append(headersEncrypted ? "-mhe=on" : "-mhe=off") }
            if type.lowercased() == "zip" { a.append("-mem=AES256") }
            a.append("-p")
        }
        return a + progress + common + ["--", archive] + items
    }

    /// True if this argv makes 7zz prompt for a password when a password is supplied.
    public static func usesPasswordFlag(_ args: [String]) -> Bool { args.contains("-p") }
}
