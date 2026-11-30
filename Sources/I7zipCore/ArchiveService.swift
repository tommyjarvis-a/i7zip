import Foundation

public enum ConflictChoice: Sendable, Equatable { case replace, keepBoth, skip }

public struct ConflictDecision: Sendable, Equatable {
    public var choice: ConflictChoice
    public var applyToAll: Bool
    public init(_ choice: ConflictChoice, applyToAll: Bool = false) { self.choice = choice; self.applyToAll = applyToAll }
}

public struct ConflictInfo: Sendable {
    public var name: String
    public var existing: URL
    public var existingIsDirectory: Bool
}

/// Asked whenever an output already exists. Return nil to cancel the operation.
public typealias ConflictResolver = @Sendable (ConflictInfo) async -> ConflictDecision?

/// Progress callback payload for long operations.
public struct OperationProgress: Sendable {
    public var percent: Int
    public var currentFile: String?
    /// Bytes written so far (create: size of the partial archive).
    public var outputBytes: UInt64?
}
public typealias ProgressHandler = @Sendable (OperationProgress) -> Void

/// An archive that has been listed successfully.
public struct OpenedArchive: Sendable {
    /// What the user opened.
    public var displayURL: URL
    /// What 7zz operates on (differs for .tar.gz etc., where the inner tar is unpacked to a temp file).
    public var workingURL: URL
    public var listing: ArchiveListing
    /// File names are encrypted (listing needed the password).
    public var headersEncrypted: Bool
    /// Temp directory owned by this archive (inner tar); removed by `close()`.
    public var tempDirectory: URL?
    /// Outer format for compressed tars ("gzip", "xz", …).
    public var outerType: String?

    public var displayName: String { displayURL.lastPathComponent }
    public var needsPassword: Bool { headersEncrypted || listing.anyEncrypted }
    public var formatType: String { outerType.map { "\(listing.info.type).\($0)" } ?? listing.info.type }

    public func close() {
        if let t = tempDirectory { try? FileManager.default.removeItem(at: t) }
    }

    /// "project-backup.7z" → "project-backup"; "x.tar.gz" → "x"; "v.7z.001" → "v".
    public var baseName: String { ArchiveService.baseName(of: displayURL) }
}

/// Asked once per extraction when the archive is quarantined but the destination
/// volume can't store the tag. Return true for "Extract Anyway", false to cancel.
public typealias UntaggedVolumeResolver = @Sendable (_ destination: URL) async -> Bool

public struct ExtractResult: Sendable {
    /// True when the user chose to extract a quarantined archive without tags.
    public var untagged = false
    public var extracted: [URL] = []
    public var skipped: [String] = []
    public var warnings: [String] = []
}

public struct TestResult: Sendable {
    public var passed: Bool
    public var message: String
}

/// High-level operations on top of `SevenZip`. Platform independent.
public struct ArchiveService: Sendable {
    public let sevenZip: SevenZip
    /// Used to carry the archive's quarantine flag onto everything extracted from it.
    public let xattrs: any ExtendedAttributes
    public init(sevenZip: SevenZip, xattrs: any ExtendedAttributes = SystemExtendedAttributes()) {
        self.sevenZip = sevenZip; self.xattrs = xattrs
    }

    /// One-line diagnostics (the app routes this to the system log). Never gets passwords.
    public static var diagnostics: @Sendable (String) -> Void = { line in
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    public static let untaggedPrompt = "This location can't keep macOS's downloaded-file safety tag. Extract anyway?"
    public static let untaggedRefused = "This location can't keep macOS's downloaded-file safety tag, so nothing was extracted. Choose a folder on your Mac's disk instead."

    static let stagingPrefix = ".i7zip-staging-"
    static let partialPrefix = ".i7zip-partial-"

    // MARK: Open / list

    /// List an archive. Tries without a password first; if 7zz needs one and
    /// `password` is given, retries with it. Throws `.passwordRequired` or
    /// `.wrongPassword` so the UI can prompt.
    public func open(_ url: URL, password: String? = nil, job: SevenZipJob? = nil, onProgress: ProgressHandler? = nil) async throws -> OpenedArchive {
        var (listing, headersEncrypted) = try await list(url, password: password, job: job)
        var opened = OpenedArchive(displayURL: url, workingURL: url, listing: listing, headersEncrypted: headersEncrypted, tempDirectory: nil, outerType: nil)

        // .tar.gz / .tgz / .tar.xz …: unpack the inner tar so it can be browsed.
        let streamTypes: Set<String> = ["gzip", "xz", "bzip2", "zstd", "lzma", "z", "lz", "lz4"]
        if streamTypes.contains(listing.info.type.lowercased()), listing.entries.count == 1,
           let inner = listing.entries.first, !inner.isDirectory,
           inner.path.lowercased().hasSuffix(".tar") || FormatTable.looksLikeCompressedTar(url),
           PathSafety.check(path: inner.path) == nil, PathSafety.components(of: inner.path).count == 1 {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("i7zip-open-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            do {
                let r = try await sevenZip.run(ArgumentBuilder.extract(archive: url.path, output: tmp.path), password: nil, job: job, onProgress: progressAdapter(onProgress))
                if let e = SevenZip.classify(r, passwordGiven: false) { throw e }
                let innerURL = tmp.appendingPathComponent(PathSafety.components(of: inner.path)[0])
                // The unpacked inner tar is derived from the (possibly quarantined) download.
                try Quarantine.propagate(from: url, to: [tmp], xattrs: xattrs)
                (listing, headersEncrypted) = try await list(innerURL, password: nil, job: job)
                if listing.info.type.lowercased() == "tar" {
                    opened = OpenedArchive(displayURL: url, workingURL: innerURL, listing: listing, headersEncrypted: false, tempDirectory: tmp, outerType: opened.listing.info.type)
                } else {
                    try? FileManager.default.removeItem(at: tmp)
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
        }
        return opened
    }

    func list(_ url: URL, password: String?, job: SevenZipJob?) async throws -> (ArchiveListing, Bool) {
        let args = ArgumentBuilder.list(archive: url.path)
        let r = try await sevenZip.run(args, password: nil, job: job)
        switch SevenZip.classify(r, passwordGiven: false) {
        case nil:
            return (SltParser.parse(r.stdoutText), false)
        case .passwordRequired?:
            guard let pw = password, !pw.isEmpty else { throw SevenZipError.passwordRequired }
            let r2 = try await sevenZip.run(args, password: pw, job: job)
            if let e = SevenZip.classify(r2, passwordGiven: true) { throw e }
            return (SltParser.parse(r2.stdoutText), true)
        case let e?:
            throw e
        }
    }

    // MARK: Extract

    /// Extract all entries (`selection == nil`) or the given tree nodes'
    /// archive paths into `destination`, through a staging directory.
    public func extract(_ archive: OpenedArchive, password: String?, selection: [String]? = nil, destination: URL,
                        wrapMultipleInFolder: Bool = true, conflict: ConflictResolver,
                        untaggedVolume: UntaggedVolumeResolver? = nil,
                        job: SevenZipJob? = nil, onProgress: ProgressHandler? = nil) async throws -> ExtractResult {
        let fm = FileManager.default
        var result = ExtractResult()

        // 1. Validate the listing before anything touches the disk.
        let selected = selection.map { Self.topMost($0) }
        let entries: [ArchiveEntry]
        if let sel = selected {
            entries = archive.listing.entries.filter { e in
                let p = PathSafety.components(of: e.path).joined(separator: "/")
                return sel.contains { s in
                    let sp = PathSafety.components(of: s).joined(separator: "/")
                    return p == sp || p.hasPrefix(sp + "/")
                }
            }
        } else {
            entries = archive.listing.entries
        }
        let issues = PathSafety.validate(entries)
        if !issues.isEmpty { throw SevenZipError.unsafeEntries(issues) }
        // Same name twice (or names that differ only in case, which collide on a
        // case-insensitive Mac volume): 7zz renames the extra copies (-aou), never overwrites.
        let dups = PathSafety.duplicatePaths(entries)
        if !dups.isEmpty {
            result.warnings.append("\(dups.count) item(s) have the same name as another item in the archive (possibly differing only in case); the extra copies were saved with a “_1” suffix: " + dups.prefix(5).joined(separator: ", "))
        }

        // 2. Extract into a hidden staging directory inside the destination.
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: destination.path, isDirectory: &isDir), isDir.boolValue else {
            throw SevenZipError.invalidRequest("The destination folder doesn't exist.")
        }
        let staging = destination.appendingPathComponent(Self.stagingPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }

        // Quarantined archive: make sure this volume can keep the tag before
        // anything is extracted. If it can't, ask once (Cancel = nothing written).
        var quarantine = Quarantine.value(of: archive.displayURL, xattrs: xattrs)
        func allowUntagged(_ code: Int32) async throws {
            guard let ask = untaggedVolume else { throw SevenZipError.invalidRequest(Self.untaggedRefused) }
            guard await ask(destination) else { throw SevenZipError.cancelled }
            quarantine = nil
            result.untagged = true
            result.warnings.append("Extracted without macOS's downloaded-file safety tag (this location can't store it).")
            Self.diagnostics("i7zip: extracting \(archive.displayName) to \(destination.path) without quarantine tags (setxattr errno \(code)); user chose Extract Anyway")
        }
        if let q = quarantine, case .unsupported(let code) = try Quarantine.probe(q, in: staging, xattrs: xattrs) {
            try await allowUntagged(code)
        }

        let args = ArgumentBuilder.extract(archive: archive.workingURL.path, output: staging.path, items: selected ?? [])
        let r = try await sevenZip.run(args, password: password, job: job, onProgress: progressAdapter(onProgress))
        let text = r.combinedText
        let dangerous = SevenZip.ignoredDangerousLinks(in: text)
        if var err = SevenZip.classify(r, passwordGiven: !(password ?? "").isEmpty) {
            // 7zz exits 2 when its own link check skipped a link; that alone is a warning.
            if case .failed = err, !dangerous.isEmpty {
                let msg = SevenZip.errorMessage(from: text)
                let other = msg.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.contains("Dangerous link path") && !$0.hasPrefix("Errors:") }
                if other.isEmpty { err = .failed(code: 0, message: "") }
            }
            if case .failed(let code, _) = err, code == 0 {
                // downgraded to warning
            } else {
                throw err
            }
        }
        for link in dangerous {
            result.warnings.append("Symbolic link not restored (points outside its folder): \(link)")
            // 7zz leaves an empty placeholder file; remove it.
            let placeholder = staging.appendingPathComponent(PathSafety.components(of: link).joined(separator: "/"))
            if let a = try? fm.attributesOfItem(atPath: placeholder.path), (a[.type] as? FileAttributeType) == .typeRegular, (a[.size] as? NSNumber)?.intValue == 0 {
                try? fm.removeItem(at: placeholder)
            }
        }

        // 3. Verify what was written.
        let postIssues = PathSafety.verifyTree(root: staging)
        if !postIssues.isEmpty { throw SevenZipError.unsafeEntries(postIssues) }

        // 4. Work out what to move.
        var moves: [(URL, String)] = []
        if let sel = selected {
            for s in sel {
                let comps = PathSafety.components(of: s)
                guard let last = comps.last else { continue }
                let src = staging.appendingPathComponent(comps.joined(separator: "/"))
                if fm.fileExists(atPath: src.path) || (try? fm.destinationOfSymbolicLink(atPath: src.path)) != nil {
                    moves.append((src, last))
                }
            }
        } else {
            let children = (try? fm.contentsOfDirectory(atPath: staging.path)) ?? []
            if children.count > 1 && wrapMultipleInFolder {
                // Several top-level items: keep them together in a folder named after the archive.
                let wrapper = staging.appendingPathComponent(Self.stagingPrefix + "wrap", isDirectory: true)
                try fm.createDirectory(at: wrapper, withIntermediateDirectories: false)
                for c in children { try fm.moveItem(at: staging.appendingPathComponent(c), to: wrapper.appendingPathComponent(c)) }
                moves.append((wrapper, archive.baseName))
            } else {
                for c in children { moves.append((staging.appendingPathComponent(c), c)) }
            }
        }

        // 5. Quarantine: everything extracted from a quarantined archive gets the
        //    same com.apple.quarantine value (Archive Utility behaviour), before it
        //    leaves staging, so Gatekeeper still checks apps and scripts inside.
        if let q = quarantine {
            do {
                try Quarantine.apply(q, to: moves.map { $0.0 }, xattrs: xattrs)
            } catch let e as XattrError where e.meansUnsupportedVolume && !result.untagged {
                // The probe passed but the volume refused anyway: same question, still asked only once.
                try await allowUntagged(e.code)
            }
        }

        // 6. Move into place, asking before replacing anything.
        var applyAll: ConflictChoice? = nil
        for (src, name) in moves {
            var dest = destination.appendingPathComponent(name)
            if Self.exists(dest) {
                var choice: ConflictChoice
                if let a = applyAll {
                    choice = a
                } else {
                    var d: ObjCBool = false
                    _ = fm.fileExists(atPath: dest.path, isDirectory: &d)
                    guard let decision = await conflict(ConflictInfo(name: name, existing: dest, existingIsDirectory: d.boolValue)) else {
                        throw SevenZipError.cancelled
                    }
                    choice = decision.choice
                    if decision.applyToAll { applyAll = choice }
                }
                switch choice {
                case .skip:
                    result.skipped.append(name); continue
                case .keepBoth:
                    dest = PathSafety.uniqueName(for: dest)
                case .replace:
                    try Self.discard(dest)
                }
            }
            try fm.moveItem(at: src, to: dest)
            result.extracted.append(dest)
        }
        return result
    }

    /// Extract a single node to a fresh temp folder (drag-out). Returns the file URL.
    /// Lives in our own temp folder (the boot volume), so the untagged-volume
    /// question normally can't come up; `untaggedVolume` is passed through anyway.
    public func extractForDrag(_ archive: OpenedArchive, password: String?, archivePath: String,
                               untaggedVolume: UntaggedVolumeResolver? = nil) async throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("i7zip-drag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        do {
            let r = try await extract(archive, password: password, selection: [archivePath], destination: tmp,
                                      conflict: { _ in ConflictDecision(.keepBoth) }, untaggedVolume: untaggedVolume)
            guard let url = r.extracted.first else { throw SevenZipError.failed(code: 2, message: "Nothing was extracted.") }
            return url
        } catch {
            try? FileManager.default.removeItem(at: tmp) // leave no empty temp folder behind
            throw error
        }
    }

    // MARK: Test

    public func test(_ archive: OpenedArchive, password: String?, job: SevenZipJob? = nil, onProgress: ProgressHandler? = nil) async throws -> TestResult {
        let r = try await sevenZip.run(ArgumentBuilder.test(archive: archive.workingURL.path), password: password, job: job, onProgress: progressAdapter(onProgress))
        switch SevenZip.classify(r, passwordGiven: !(password ?? "").isEmpty) {
        case nil:
            return TestResult(passed: true, message: r.exitCode == 1 ? "Test finished with warnings." : "No errors found.")
        case .failed(_, let msg)?:
            return TestResult(passed: false, message: msg.isEmpty ? "The archive has errors." : msg)
        case let e?:
            throw e
        }
    }

    // MARK: Create

    public func create(items: [URL], options: CreateOptions, destinationDirectory: URL, conflict: ConflictResolver,
                       job: SevenZipJob? = nil, onProgress: ProgressHandler? = nil) async throws -> [URL] {
        let fm = FileManager.default
        guard !items.isEmpty else { throw SevenZipError.invalidRequest("Choose at least one item to compress.") }
        if let problem = options.validationMessage { throw SevenZipError.invalidRequest(problem) }
        if options.format.singleFileOnly {
            var d: ObjCBool = false
            guard items.count == 1, fm.fileExists(atPath: items[0].path, isDirectory: &d), !d.boolValue else {
                throw SevenZipError.invalidRequest("gzip and xz wrap a single file only. Choose 7z, zip or tar for folders or several items.")
            }
        }
        for i in items where !Self.exists(i) { throw SevenZipError.invalidRequest("\(i.lastPathComponent) no longer exists.") }

        var final = destinationDirectory.appendingPathComponent(options.fileName)
        let split = options.volumes.switchValue != nil
        var replaceExisting = false
        if Self.exists(final) || (split && Self.exists(URL(fileURLWithPath: final.path + ".001"))) {
            var d: ObjCBool = false
            _ = fm.fileExists(atPath: final.path, isDirectory: &d)
            guard let decision = await conflict(ConflictInfo(name: final.lastPathComponent, existing: final, existingIsDirectory: d.boolValue)) else {
                throw SevenZipError.cancelled
            }
            switch decision.choice {
            case .skip: throw SevenZipError.cancelled
            case .keepBoth: final = PathSafety.uniqueName(for: final)
            case .replace: replaceExisting = true
            }
        }

        let partial = destinationDirectory.appendingPathComponent(Self.partialPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: partial, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: partial) }
        let out = partial.appendingPathComponent(final.lastPathComponent)

        // Exclude our own partial folder, in case the destination is inside an item being compressed.
        let args = ArgumentBuilder.create(output: out.path, items: items.map { $0.path }, options: options, exclude: [partial.lastPathComponent])
        let handler: (@Sendable (ProgressUpdate) -> Void)? = onProgress.map { cb in
            { @Sendable u in cb(OperationProgress(percent: u.percent, currentFile: u.currentFile, outputBytes: Self.directorySize(partial))) }
        }
        let r = try await sevenZip.run(args, password: options.hasPassword ? options.password : nil, job: job, onProgress: handler)
        if let e = SevenZip.classify(r, passwordGiven: options.hasPassword) { throw e }

        let produced = ((try? fm.contentsOfDirectory(atPath: partial.path)) ?? []).sorted()
        guard !produced.isEmpty else { throw SevenZipError.failed(code: r.exitCode, message: "7-Zip didn't produce an archive.") }
        if replaceExisting {
            try Self.discard(final)
            var n = 1
            while true {
                let vol = URL(fileURLWithPath: final.path + String(format: ".%03d", n))
                guard Self.exists(vol) else { break }
                try Self.discard(vol); n += 1
            }
        }
        var results: [URL] = []
        for name in produced {
            let target = destinationDirectory.appendingPathComponent(name.replacingOccurrences(of: out.lastPathComponent, with: final.lastPathComponent))
            try fm.moveItem(at: partial.appendingPathComponent(name), to: target)
            results.append(target)
        }
        return results
    }

    /// Add items to the root of an open 7z/zip/tar archive (7zz updates it in place via its own temp file).
    public func add(items: [URL], to archive: OpenedArchive, password: String?, job: SevenZipJob? = nil, onProgress: ProgressHandler? = nil) async throws {
        guard archive.tempDirectory == nil, FormatTable.canUpdate(type: archive.listing.info.type), archive.listing.info.containers.isEmpty else {
            throw SevenZipError.invalidRequest("Items can only be added to 7z, zip and tar archives that aren't split or compressed tars.")
        }
        let args = ArgumentBuilder.add(archive: archive.workingURL.path, items: items.map { $0.path }, type: archive.listing.info.type,
                                       password: password, headersEncrypted: archive.headersEncrypted)
        let r = try await sevenZip.run(args, password: password, job: job, onProgress: progressAdapter(onProgress))
        if let e = SevenZip.classify(r, passwordGiven: !(password ?? "").isEmpty) { throw e }
    }

    // MARK: Helpers

    func progressAdapter(_ cb: ProgressHandler?) -> (@Sendable (ProgressUpdate) -> Void)? {
        guard let cb = cb else { return nil }
        return { @Sendable u in cb(OperationProgress(percent: u.percent, currentFile: u.currentFile, outputBytes: nil)) }
    }

    /// Drop selections nested inside other selections.
    static func topMost(_ paths: [String]) -> [String] {
        let norm = paths.map { ($0, PathSafety.components(of: $0).joined(separator: "/")) }
        return norm.filter { p in !norm.contains { q in q.1 != p.1 && p.1.hasPrefix(q.1 + "/") } }.map { $0.0 }
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// Self-tests turn this off so they don't fill the user's Trash.
    public static var replaceUsesTrash = true

    /// Replace = move the old item to the Trash (macOS), so nothing is lost by accident.
    static func discard(_ url: URL) throws {
        #if os(macOS)
        if replaceUsesTrash {
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); return } catch {}
        }
        #endif
        try FileManager.default.removeItem(at: url)
    }

    public static func directorySize(_ dir: URL) -> UInt64 {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.reduce(0) { acc, n in
            acc + ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(n).path)[.size] as? NSNumber)?.uint64Value ?? 0)
        }
    }

    /// Total bytes of files/folders on disk (for create progress).
    public static func totalSize(of items: [URL]) -> UInt64 {
        let fm = FileManager.default
        var total: UInt64 = 0
        for item in items {
            var d: ObjCBool = false
            guard fm.fileExists(atPath: item.path, isDirectory: &d) else { continue }
            if d.boolValue {
                if let en = fm.enumerator(atPath: item.path) {
                    while let rel = en.nextObject() as? String {
                        if let a = try? fm.attributesOfItem(atPath: item.appendingPathComponent(rel).path),
                           (a[.type] as? FileAttributeType) == .typeRegular {
                            total += (a[.size] as? NSNumber)?.uint64Value ?? 0
                        }
                    }
                }
            } else {
                total += ((try? fm.attributesOfItem(atPath: item.path)[.size]) as? NSNumber)?.uint64Value ?? 0
            }
        }
        return total
    }

    public static func baseName(of url: URL) -> String {
        var name = url.lastPathComponent
        let lower = name.lowercased()
        if let r = lower.range(of: #"\.(part0*1\.rar|7z\.0*1|zip\.0*1|tar\.0*1|0*1)$"#, options: .regularExpression) {
            name = String(name[..<name.index(name.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.lowerBound))])
            return name.isEmpty ? "Archive" : name
        }
        for suffix in FormatTable.compressedTarSuffixes where lower.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }
}
