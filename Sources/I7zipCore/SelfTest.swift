import Foundation

/// End-to-end checks against the real 7zz on generated fixtures. Run by
/// `i7zip --selftest` inside the built app (macOS) and by `swift test` /
/// `i7zip-selftest` on Linux.
public enum SelfTest {
    public struct Report: Sendable {
        public var passed: [String] = []
        public var failed: [String] = []
        public var ok: Bool { failed.isEmpty && !passed.isEmpty }
    }

    final class Log: @unchecked Sendable {
        var report = Report()
        let sink: @Sendable (String) -> Void
        init(_ sink: @escaping @Sendable (String) -> Void) { self.sink = sink }
        func pass(_ n: String) { report.passed.append(n); sink("PASS \(n)") }
        func fail(_ n: String, _ why: String) { report.failed.append(n); sink("FAIL \(n): \(why)") }
        func check(_ n: String, _ cond: Bool, _ why: @autoclosure () -> String = "") { cond ? pass(n) : fail(n, why()) }
    }

    struct Failure: Error, CustomStringConvertible { var description: String }

    public static func run(sevenZip: SevenZip, log sink: @escaping @Sendable (String) -> Void) async -> Report {
        let log = Log(sink)
        let fm = FileManager.default
        let svc = ArchiveService(sevenZip: sevenZip)
        let previousTrash = ArchiveService.replaceUsesTrash
        ArchiveService.replaceUsesTrash = false
        defer { ArchiveService.replaceUsesTrash = previousTrash }

        let root = fm.temporaryDirectory.appendingPathComponent("i7zip selftest \(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let keepBoth: ConflictResolver = { _ in ConflictDecision(.keepBoth) }

        do {
            // 7zz runs
            let banner = sevenZip.versionBanner() ?? ""
            log.check("7zz runs (\(banner.prefix(40)))", banner.contains("7-Zip"), "no banner")

            // Fixtures (paths with spaces and Unicode on purpose)
            let src = root.appendingPathComponent("src", isDirectory: true)
            try fm.createDirectory(at: src.appendingPathComponent("sub dir"), withIntermediateDirectories: true)
            let hello = Data("hello from i7zip\n".utf8)
            let unicode = Data("Ünïcødé ✓\n".utf8)
            var rng = SystemRandomNumberGenerator()
            let big = Data((0..<1_500_000).map { _ in UInt8.random(in: 0...255, using: &rng) })
            try hello.write(to: src.appendingPathComponent("hello.txt"))
            try unicode.write(to: src.appendingPathComponent("Ünïcødé ✓.txt"))
            try hello.write(to: src.appendingPathComponent("star*name?.txt"))
            try big.write(to: src.appendingPathComponent("sub dir/data.bin"))
            try fm.createSymbolicLink(atPath: src.appendingPathComponent("sub dir/inside-link").path, withDestinationPath: "data.bin")
            let expected: [(String, Data)] = [("src/hello.txt", hello), ("src/Ünïcødé ✓.txt", unicode),
                                              ("src/star*name?.txt", hello), ("src/sub dir/data.bin", big)]
            let out = root.appendingPathComponent("archives", isDirectory: true)
            try fm.createDirectory(at: out, withIntermediateDirectories: true)

            func verifyExtracted(_ dir: URL, _ name: String) {
                var bad: [String] = []
                for (p, d) in expected where (try? Data(contentsOf: dir.appendingPathComponent(p))) != d { bad.append(p) }
                log.check("\(name): extracted files match", bad.isEmpty, "mismatch: \(bad)")
            }

            // 1. Plain create → list → test → extract, per multi-file format
            for fmt in [CreateFormat.sevenZ, .zip, .tar] {
                let made = try await svc.create(items: [src], options: CreateOptions(name: "plain-\(fmt.rawValue)", format: fmt), destinationDirectory: out, conflict: keepBoth)
                log.check("\(fmt.rawValue): create", made.count == 1 && fm.fileExists(atPath: made[0].path))
                let opened = try await svc.open(made[0])
                let paths = Set(opened.listing.entries.map { $0.path })
                log.check("\(fmt.rawValue): list", expected.allSatisfy { paths.contains($0.0) } && !opened.needsPassword, "entries: \(paths.sorted())")
                let link = opened.listing.entries.first { $0.path == "src/sub dir/inside-link" }
                log.check("\(fmt.rawValue): symlink stored as link", link?.isSymlink == true, "link entry: \(String(describing: link))")
                let t = try await svc.test(opened, password: nil)
                log.check("\(fmt.rawValue): test", t.passed, t.message)
                let dest = root.appendingPathComponent("x-\(fmt.rawValue)", isDirectory: true)
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                let r = try await svc.extract(opened, password: nil, destination: dest, conflict: keepBoth)
                log.check("\(fmt.rawValue): extract all", r.extracted.map { $0.lastPathComponent } == ["src"], "\(r.extracted)")
                verifyExtracted(dest, fmt.rawValue)
                let restored = (try? fm.destinationOfSymbolicLink(atPath: dest.appendingPathComponent("src/sub dir/inside-link").path)) == "data.bin"
                log.check("\(fmt.rawValue): in-folder symlink restored", restored, "warnings: \(r.warnings)")
                let leftovers = ((try? fm.contentsOfDirectory(atPath: dest.path)) ?? []).filter { $0.hasPrefix(".i7zip") }
                log.check("\(fmt.rawValue): staging cleaned up", leftovers.isEmpty, "\(leftovers)")
            }

            // 2. gz / xz single file
            for fmt in [CreateFormat.gz, .xz] {
                let file = src.appendingPathComponent("sub dir/data.bin")
                let made = try await svc.create(items: [file], options: CreateOptions(name: "data.bin", format: fmt), destinationDirectory: out, conflict: keepBoth)
                let opened = try await svc.open(made[0])
                let dest = root.appendingPathComponent("x-\(fmt.rawValue)", isDirectory: true)
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                let r = try await svc.extract(opened, password: nil, destination: dest, conflict: keepBoth)
                let got = r.extracted.first.flatMap { try? Data(contentsOf: $0) }
                log.check("\(fmt.rawValue): create/list/extract single file", got == big, "\(r.extracted)")
                log.check("\(fmt.rawValue): lists the one stream by name", opened.listing.entries.map { $0.path } == ["data.bin"], "\(opened.listing.entries.map { $0.path })")
                do {
                    _ = try await svc.create(items: [src], options: CreateOptions(name: "bad", format: fmt), destinationDirectory: out, conflict: keepBoth)
                    log.fail("\(fmt.rawValue): folder refused", "created anyway")
                } catch SevenZipError.invalidRequest {
                    log.pass("\(fmt.rawValue): folder refused")
                }
            }

            // 3. 7z with password + encrypted file names
            let pw = "correct horse ✓ battery"
            let enc = try await svc.create(items: [src], options: CreateOptions(name: "secret", format: .sevenZ, password: pw, encryptFileNames: true), destinationDirectory: out, conflict: keepBoth)[0]
            await expectError("7z+names: open without password", .passwordRequired, log) { _ = try await svc.open(enc) }
            await expectError("7z+names: wrong password", .wrongPassword, log) { _ = try await svc.open(enc, password: "nope") }
            let encOpened = try await svc.open(enc, password: pw)
            log.check("7z+names: open with password", encOpened.headersEncrypted && encOpened.listing.isAES256, "headersEncrypted=\(encOpened.headersEncrypted)")
            let encTest = try await svc.test(encOpened, password: pw)
            log.check("7z+names: test", encTest.passed, encTest.message)
            let encDest = root.appendingPathComponent("x-secret", isDirectory: true)
            try fm.createDirectory(at: encDest, withIntermediateDirectories: true)
            await expectError("7z+names: extract wrong password", .wrongPassword, log) {
                _ = try await svc.extract(encOpened, password: "nope", destination: encDest, conflict: keepBoth)
            }
            log.check("7z+names: wrong password leaves nothing", ((try? fm.contentsOfDirectory(atPath: encDest.path)) ?? []).isEmpty)
            _ = try await svc.extract(encOpened, password: pw, destination: encDest, conflict: keepBoth)
            verifyExtracted(encDest, "7z+names")

            // 4. zip AES-256
            await expectError("zip AES: non-ASCII password refused up front", .invalidRequest(CreateOptions(name: "x", format: .zip, password: pw).validationMessage ?? "?"), log) {
                _ = try await svc.create(items: [src], options: CreateOptions(name: "secret", format: .zip, password: pw), destinationDirectory: out, conflict: keepBoth)
            }
            let zipPw = "Zip-Pass 123!"
            let zip = try await svc.create(items: [src], options: CreateOptions(name: "secret", format: .zip, password: zipPw), destinationDirectory: out, conflict: keepBoth)[0]
            let zipOpened = try await svc.open(zip)
            log.check("zip AES: listed without password, marked encrypted AES-256", zipOpened.needsPassword && zipOpened.listing.isAES256 && !zipOpened.headersEncrypted)
            let zipDest = root.appendingPathComponent("x-zip-aes", isDirectory: true)
            try fm.createDirectory(at: zipDest, withIntermediateDirectories: true)
            await expectError("zip AES: extract without password", .passwordRequired, log) {
                _ = try await svc.extract(zipOpened, password: nil, destination: zipDest, conflict: keepBoth)
            }
            await expectError("zip AES: extract wrong password", .wrongPassword, log) {
                _ = try await svc.extract(zipOpened, password: "nope", destination: zipDest, conflict: keepBoth)
            }
            _ = try await svc.extract(zipOpened, password: zipPw, destination: zipDest, conflict: keepBoth)
            verifyExtracted(zipDest, "zip AES")

            // 5. Split volumes
            let vols = try await svc.create(items: [src], options: CreateOptions(name: "split", format: .sevenZ, level: .store, volumes: .custom(megabytes: 1)), destinationDirectory: out, conflict: keepBoth)
            log.check("split: created volumes", vols.count >= 2 && vols[0].lastPathComponent == "split.7z.001", "\(vols.map { $0.lastPathComponent })")
            let volOpened = try await svc.open(vols[0])
            let volDest = root.appendingPathComponent("x-split", isDirectory: true)
            try fm.createDirectory(at: volDest, withIntermediateDirectories: true)
            _ = try await svc.extract(volOpened, password: nil, destination: volDest, conflict: keepBoth)
            verifyExtracted(volDest, "split")

            // 6. Selected extraction
            let plain = try await svc.open(out.appendingPathComponent("plain-7z.7z"))
            let selDest = root.appendingPathComponent("x-selected", isDirectory: true)
            try fm.createDirectory(at: selDest, withIntermediateDirectories: true)
            let sel = try await svc.extract(plain, password: nil, selection: ["src/sub dir", "src/star*name?.txt"], destination: selDest, conflict: keepBoth)
            let selNames = Set(((try? fm.contentsOfDirectory(atPath: selDest.path)) ?? []))
            log.check("selected: only chosen items, without parent folders", selNames == ["sub dir", "star*name?.txt"] && (try? Data(contentsOf: selDest.appendingPathComponent("sub dir/data.bin"))) == big, "\(selNames) \(sel.extracted)")

            // 7. Conflicts: keep both, skip, replace
            let r2 = try await svc.extract(plain, password: nil, destination: selDest, conflict: keepBoth)
            _ = r2
            let r3 = try await svc.extract(plain, password: nil, selection: ["src/hello.txt"], destination: selDest, conflict: keepBoth)
            let r4 = try await svc.extract(plain, password: nil, selection: ["src/hello.txt"], destination: selDest, conflict: { _ in ConflictDecision(.keepBoth) })
            log.check("conflict: keep both", r3.extracted.first?.lastPathComponent == "hello.txt" && r4.extracted.first?.lastPathComponent == "hello 2.txt", "\(r3.extracted) \(r4.extracted)")
            let r5 = try await svc.extract(plain, password: nil, selection: ["src/hello.txt"], destination: selDest, conflict: { _ in ConflictDecision(.skip) })
            log.check("conflict: skip", r5.extracted.isEmpty && r5.skipped == ["hello.txt"])
            try Data("old".utf8).write(to: selDest.appendingPathComponent("hello.txt"))
            _ = try await svc.extract(plain, password: nil, selection: ["src/hello.txt"], destination: selDest, conflict: { _ in ConflictDecision(.replace) })
            log.check("conflict: replace", (try? Data(contentsOf: selDest.appendingPathComponent("hello.txt"))) == hello)
            let again = try await svc.create(items: [src], options: CreateOptions(name: "plain-7z", format: .sevenZ), destinationDirectory: out, conflict: keepBoth)
            log.check("create: never overwrites (keep both)", again.first?.lastPathComponent == "plain-7z 2.7z", "\(again)")
            await expectError("create: cancel at conflict prompt", .cancelled, log) {
                _ = try await svc.create(items: [src], options: CreateOptions(name: "plain-7z", format: .sevenZ), destinationDirectory: out, conflict: { _ in nil })
            }

            // 8. Hostile archives must be refused, with nothing written
            let hostile: [(String, [(String, TarWriter.Kind)])] = [
                ("traversal", [("ok.txt", .file(hello)), ("../evil.txt", .file(hello))]),
                ("deep traversal", [("a/../../evil.txt", .file(hello))]),
                ("absolute", [("/tmp/i7zip-evil-abs.txt", .file(hello))]),
                ("symlink escape", [("lnk", .symlink("../../outside")), ("ok.txt", .file(hello))]),
                ("absolute symlink then write through it", [("lnk", .symlink("/tmp")), ("lnk/i7zip-evil-through-link.txt", .file(hello))]),
            ]
            for (name, items) in hostile {
                var tw = TarWriter()
                for (p, k) in items { tw.add(p, k) }
                let tarURL = root.appendingPathComponent("hostile-\(name.replacingOccurrences(of: " ", with: "-")).tar")
                try tw.finish().write(to: tarURL)
                let box = root.appendingPathComponent("box-\(UUID().uuidString.prefix(6))", isDirectory: true)
                let dest = box.appendingPathComponent("dest", isDirectory: true)
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                do {
                    let o = try await svc.open(tarURL)
                    _ = try await svc.extract(o, password: nil, destination: dest, conflict: keepBoth)
                    log.fail("hostile \(name): refused", "extraction succeeded")
                } catch SevenZipError.unsafeEntries(let list) {
                    let destEmpty = ((try? fm.contentsOfDirectory(atPath: dest.path)) ?? []).isEmpty
                    let boxClean = ((try? fm.contentsOfDirectory(atPath: box.path)) ?? []) == ["dest"]
                    let tmpClean = !fm.fileExists(atPath: "/tmp/i7zip-evil-abs.txt") && !fm.fileExists(atPath: "/tmp/i7zip-evil-through-link.txt")
                    log.check("hostile \(name): refused, nothing written", destEmpty && boxClean && tmpClean, "dest empty \(destEmpty), box clean \(boxClean), tmp clean \(tmpClean), \(list)")
                }
            }

            // 9. Compressed tar (.tar.gz) opens as a tar
            let tarFile = out.appendingPathComponent("plain-tar.tar")
            let tgz = try await svc.create(items: [tarFile], options: CreateOptions(name: "plain-tar.tar", format: .gz), destinationDirectory: out, conflict: keepBoth)[0]
            let tgzOpened = try await svc.open(tgz)
            log.check(".tar.gz: browses the inner tar", tgzOpened.listing.info.type.lowercased() == "tar" && tgzOpened.tempDirectory != nil && tgzOpened.listing.entries.count >= 4, "type \(tgzOpened.listing.info.type)")
            let tgzDest = root.appendingPathComponent("x-tgz", isDirectory: true)
            try fm.createDirectory(at: tgzDest, withIntermediateDirectories: true)
            _ = try await svc.extract(tgzOpened, password: nil, destination: tgzDest, conflict: keepBoth)
            verifyExtracted(tgzDest, ".tar.gz")
            tgzOpened.close()
            log.check(".tar.gz: temp removed on close", !fm.fileExists(atPath: tgzOpened.tempDirectory!.path))

            // 9b. Every compressed-tar spelling browses the inner tar (xz/bzip2 store no name)
            for (name, type) in [("ct.tar.xz", "xz"), ("ct.txz", "xz"), ("ct.tar.bz2", "bzip2"), ("ct.tbz2", "bzip2"), ("ct.tgz", "gzip")] {
                let arc = out.appendingPathComponent(name)
                let mk = try await sevenZip.run(["a", "-t" + type, "-spd", "-bso0", "-bsp0", "--", arc.path, tarFile.path], password: nil)
                guard mk.exitCode == 0 else { log.fail("\(name): fixture", "7zz exit \(mk.exitCode)"); continue }
                let o = try await svc.open(arc)
                log.check("\(name): browses the inner tar", o.listing.info.type.lowercased() == "tar" && o.tempDirectory != nil && o.listing.entries.count >= 4,
                          "type \(o.listing.info.type), \(o.listing.entries.count) entries")
                let d = root.appendingPathComponent("x-\(name)", isDirectory: true)
                try fm.createDirectory(at: d, withIntermediateDirectories: true)
                _ = try await svc.extract(o, password: nil, destination: d, conflict: keepBoth)
                verifyExtracted(d, name)
                o.close()
            }

            // 9c. Quarantine is carried from a downloaded archive to everything taken out of it
            try await quarantineChecks(svc: svc, root: root, out: out, plainTgz: tgz, log: log)

            // 9d. Duplicate names never overwrite each other
            let dupTar = out.appendingPathComponent("dups.tar")
            var dupWriter = TarWriter()
            dupWriter.add("d/x", .file(Data("one\n".utf8)))
            dupWriter.add("d/x", .file(Data("two\n".utf8)))
            try dupWriter.finish().write(to: dupTar)
            let dupOpened = try await svc.open(dupTar)
            let dupDest = root.appendingPathComponent("x-dups", isDirectory: true)
            try fm.createDirectory(at: dupDest, withIntermediateDirectories: true)
            let dupR = try await svc.extract(dupOpened, password: nil, destination: dupDest, conflict: keepBoth)
            let dupFiles = ((try? fm.contentsOfDirectory(atPath: dupDest.appendingPathComponent("d").path)) ?? []).sorted()
            let dupContents = Set(dupFiles.compactMap { try? String(contentsOf: dupDest.appendingPathComponent("d/\($0)"), encoding: .utf8) })
            log.check("duplicates: both copies kept, with a warning", dupFiles.count == 2 && dupContents == ["one\n", "two\n"] && !dupR.warnings.isEmpty,
                      "files \(dupFiles), warnings \(dupR.warnings)")

            // 9e. Compressing a folder into itself leaves our temp folder out of the archive
            let selfDir = root.appendingPathComponent("selfpack", isDirectory: true)
            try fm.createDirectory(at: selfDir, withIntermediateDirectories: true)
            try hello.write(to: selfDir.appendingPathComponent("f.txt"))
            let selfArc = try await svc.create(items: [selfDir], options: CreateOptions(name: "selfpack", format: .sevenZ), destinationDirectory: selfDir, conflict: keepBoth)[0]
            let selfPaths = try await svc.open(selfArc).listing.entries.map { $0.path }
            log.check("create into the source folder: no temp folder inside", !selfPaths.contains { $0.contains(".i7zip") } && selfPaths.contains("selfpack/f.txt"), "\(selfPaths)")

            // 10a. Add to an existing archive (plain and header-encrypted)
            let extra = root.appendingPathComponent("added file.txt")
            try Data("added\n".utf8).write(to: extra)
            let addTarget = try await svc.create(items: [src], options: CreateOptions(name: "add-target", format: .sevenZ), destinationDirectory: out, conflict: keepBoth)[0]
            try await svc.add(items: [extra], to: try await svc.open(addTarget), password: nil)
            let afterAdd = try await svc.open(addTarget)
            log.check("add: item appears at the root", afterAdd.listing.entries.contains { $0.path == "added file.txt" } && afterAdd.listing.entries.contains { $0.path == "src/hello.txt" })
            let encAdd = try await svc.create(items: [src], options: CreateOptions(name: "add-secret", format: .sevenZ, password: pw, encryptFileNames: true), destinationDirectory: out, conflict: keepBoth)[0]
            try await svc.add(items: [extra], to: try await svc.open(encAdd, password: pw), password: pw)
            await expectError("add (encrypted): names still encrypted", .passwordRequired, log) { _ = try await svc.open(encAdd) }
            let encAfter = try await svc.open(encAdd, password: pw)
            let encAddTest = try await svc.test(encAfter, password: pw)
            log.check("add (encrypted): item added, archive tests OK", encAfter.listing.entries.contains { $0.path == "added file.txt" } && encAddTest.passed, encAddTest.message)

            // 10. Drag-out extraction
            let dragged = try await svc.extractForDrag(plain, password: nil, archivePath: "src/hello.txt")
            log.check("drag-out: extracts one file to temp", (try? Data(contentsOf: dragged)) == hello)
            try? fm.removeItem(at: dragged.deletingLastPathComponent())
            let tmpBefore = Set(((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("i7zip-drag-") })
            do { _ = try await svc.extractForDrag(plain, password: nil, archivePath: "src/no such file") } catch {}
            let tmpAfter = Set(((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("i7zip-drag-") })
            log.check("drag-out: a failed drag leaves no temp folder", tmpAfter.subtracting(tmpBefore).isEmpty, "\(tmpAfter.subtracting(tmpBefore))")

            // 11. Pause / resume, then cancel with cleanup
            let bigDir = root.appendingPathComponent("bigsrc", isDirectory: true)
            try fm.createDirectory(at: bigDir, withIntermediateDirectories: true)
            let chunk = Data((0..<4_000_000).map { _ in UInt8.random(in: 0...255, using: &rng) })
            for i in 0..<6 { try chunk.write(to: bigDir.appendingPathComponent("blob\(i).bin")) }
            let job = SevenZipJob()
            let cancelDir = root.appendingPathComponent("cancel", isDirectory: true)
            try fm.createDirectory(at: cancelDir, withIntermediateDirectories: true)
            let task = Task {
                try await svc.create(items: [bigDir], options: CreateOptions(name: "cancelled", format: .sevenZ, level: .ultra), destinationDirectory: cancelDir, conflict: keepBoth, job: job)
            }
            try await Task.sleep(nanoseconds: 400_000_000)
            job.pause()
            log.check("pause: job reports paused", job.isPaused)
            try await Task.sleep(nanoseconds: 300_000_000)
            job.resume()
            try await Task.sleep(nanoseconds: 200_000_000)
            job.cancel()
            do {
                _ = try await task.value
                log.fail("cancel: operation stopped", "finished before cancel took effect")
            } catch SevenZipError.cancelled {
                let left = (try? fm.contentsOfDirectory(atPath: cancelDir.path)) ?? []
                log.check("cancel: stopped and partial output removed", left.isEmpty, "left: \(left)")
            }
        } catch {
            log.fail("unexpected error", "\(error)")
        }
        sink("SELFTEST \(log.report.ok ? "OK" : "FAILED"): \(log.report.passed.count) passed, \(log.report.failed.count) failed")
        return log.report
    }

    /// H1: extract-all, selected folder, drag-out/open-temp (extractForDrag) and the
    /// inner tar of a .tar.gz all carry the archive's com.apple.quarantine value.
    static func quarantineChecks(svc: ArchiveService, root: URL, out: URL, plainTgz: URL, log: Log) async throws {
        let fm = FileManager.default
        let xa = svc.xattrs
        let value = Data("0083;6566c0de;Safari;5E1C3A8B-2F4D-4C6E-9A7B-1D2E3F405162".utf8)
        let q7z = out.appendingPathComponent("quarantined.7z")
        try fm.copyItem(at: out.appendingPathComponent("plain-7z.7z"), to: q7z)
        let qtgz = out.appendingPathComponent("quarantined.tar.gz")
        try fm.copyItem(at: plainTgz, to: qtgz)
        do {
            try xa.set(Quarantine.attribute, value, at: q7z.path)
            try xa.set(Quarantine.attribute, value, at: qtgz.path)
        } catch {
            #if os(macOS)
            log.fail("quarantine: fixture", "couldn't set com.apple.quarantine: \(error)")
            #else
            log.pass("quarantine: skipped (this filesystem has no user xattrs)")
            #endif
            return
        }
        func check(_ name: String, _ roots: [URL]) {
            let all = roots.flatMap { Quarantine.items(under: $0) }
            let missing = Quarantine.missing(value, under: roots, xattrs: xa)
            log.check("quarantine: \(name) (\(all.count) items)", !all.isEmpty && missing.isEmpty, "missing on: \(missing.prefix(5))")
        }
        let opened = try await svc.open(q7z)
        let keepBoth: ConflictResolver = { _ in ConflictDecision(.keepBoth) }

        let d1 = root.appendingPathComponent("q-all", isDirectory: true)
        try fm.createDirectory(at: d1, withIntermediateDirectories: true)
        check("extract all", try await svc.extract(opened, password: nil, destination: d1, conflict: keepBoth).extracted)

        let d2 = root.appendingPathComponent("q-sel", isDirectory: true)
        try fm.createDirectory(at: d2, withIntermediateDirectories: true)
        check("extract selected folder", try await svc.extract(opened, password: nil, selection: ["src/sub dir", "src/hello.txt"], destination: d2, conflict: keepBoth).extracted)

        let file = try await svc.extractForDrag(opened, password: nil, archivePath: "src/hello.txt")
        check("drag-out / open-in-app temp file", [file])
        try? fm.removeItem(at: file.deletingLastPathComponent())
        let folder = try await svc.extractForDrag(opened, password: nil, archivePath: "src/sub dir")
        check("drag-out folder", [folder])
        try? fm.removeItem(at: folder.deletingLastPathComponent())

        let tgzOpened = try await svc.open(qtgz)
        check("compressed tar: unpacked inner tar", [tgzOpened.workingURL])
        let d3 = root.appendingPathComponent("q-tgz", isDirectory: true)
        try fm.createDirectory(at: d3, withIntermediateDirectories: true)
        check("compressed tar: extracted items", try await svc.extract(tgzOpened, password: nil, destination: d3, conflict: keepBoth).extracted)
        tgzOpened.close()

        // N2: a destination that can't hold xattrs (simulated ENOTSUP on one folder).
        struct RefusingVolume: ExtendedAttributes {
            let base: any ExtendedAttributes; let refused: String; let code: Int32
            func value(_ name: String, at path: String) -> Data? { base.value(name, at: path) }
            func set(_ name: String, _ value: Data, at path: String) throws {
                if path.hasPrefix(refused) { throw XattrError(path: path, code: code) }
                try base.set(name, value, at: path)
            }
        }
        let smb = root.appendingPathComponent("q-novolume", isDirectory: true)
        try fm.createDirectory(at: smb, withIntermediateDirectories: true)
        let svcNo = ArchiveService(sevenZip: svc.sevenZip, xattrs: RefusingVolume(base: xa, refused: smb.path, code: ENOTSUP))
        let openedNo = try await svcNo.open(q7z)
        do {
            _ = try await svcNo.extract(openedNo, password: nil, destination: smb, conflict: keepBoth, untaggedVolume: { _ in false })
            log.fail("untagged volume: Cancel", "extracted anyway")
        } catch SevenZipError.cancelled {
            log.check("untagged volume: Cancel leaves nothing", ((try? fm.contentsOfDirectory(atPath: smb.path)) ?? []).isEmpty)
        }
        let previousDiag = ArchiveService.diagnostics
        ArchiveService.diagnostics = { _ in }
        let anyway = try await svcNo.extract(openedNo, password: nil, destination: smb, conflict: keepBoth, untaggedVolume: { _ in true })
        ArchiveService.diagnostics = previousDiag
        let untaggedItems = anyway.extracted.flatMap { Quarantine.items(under: $0) }
        log.check("untagged volume: Extract Anyway extracts without tags", anyway.untagged && !untaggedItems.isEmpty
                  && untaggedItems.allSatisfy { xa.value(Quarantine.attribute, at: $0) == nil }, "\(untaggedItems.count) items")
        let svcIO = ArchiveService(sevenZip: svc.sevenZip, xattrs: RefusingVolume(base: xa, refused: smb.path, code: EIO))
        let ioDest = smb.appendingPathComponent("io", isDirectory: true)
        try fm.createDirectory(at: ioDest, withIntermediateDirectories: true)
        do {
            _ = try await svcIO.extract(try await svcIO.open(q7z), password: nil, destination: ioDest, conflict: keepBoth, untaggedVolume: { _ in true })
            log.fail("untagged volume: other errors fail closed", "extracted")
        } catch is XattrError {
            log.check("untagged volume: other errors fail closed", ((try? fm.contentsOfDirectory(atPath: ioDest.path)) ?? []).isEmpty)
        }

        // Unquarantined archives add nothing.
        let d4 = root.appendingPathComponent("q-none", isDirectory: true)
        try fm.createDirectory(at: d4, withIntermediateDirectories: true)
        let plainOut = try await svc.extract(try await svc.open(out.appendingPathComponent("plain-7z.7z")), password: nil, destination: d4, conflict: keepBoth).extracted
        let tagged = plainOut.flatMap { Quarantine.items(under: $0) }.filter { xa.value(Quarantine.attribute, at: $0) != nil }
        log.check("quarantine: none added for an unquarantined archive", tagged.isEmpty, "\(tagged.prefix(3))")
    }

    static func expectError(_ name: String, _ expected: SevenZipError, _ log: Log, _ body: () async throws -> Void) async {
        do {
            try await body()
            log.fail(name, "no error (expected \(expected))")
        } catch let e as SevenZipError {
            log.check(name, e == expected, "got \(e)")
        } catch {
            log.fail(name, "got \(error)")
        }
    }
}
