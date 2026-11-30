import XCTest
@testable import I7zipCore

final class PathSafetyTests: XCTestCase {
    func testEntryPaths() {
        XCTAssertNil(PathSafety.check(path: "src/a.txt"))
        XCTAssertNil(PathSafety.check(path: "./src/a..b.txt"))
        XCTAssertEqual(PathSafety.check(path: "../evil"), .parentTraversal)
        XCTAssertEqual(PathSafety.check(path: "a/../../evil"), .parentTraversal)
        XCTAssertEqual(PathSafety.check(path: "a\\..\\..\\evil"), .parentTraversal)
        XCTAssertEqual(PathSafety.check(path: "/etc/passwd"), .absolutePath)
        XCTAssertEqual(PathSafety.check(path: "C:\\Windows\\x"), .absolutePath)
        XCTAssertEqual(PathSafety.check(path: "./"), .emptyPath)
        XCTAssertEqual(PathSafety.check(path: "a\u{0}b"), .invalidCharacter)
    }

    func testLinkResolution() {
        XCTAssertEqual(PathSafety.resolveLink(entryPath: "src/sub/link", target: "../a.txt"), ["src", "a.txt"])
        XCTAssertEqual(PathSafety.resolveLink(entryPath: "link", target: "sub/x"), ["sub", "x"])
        XCTAssertNil(PathSafety.resolveLink(entryPath: "link", target: "../x"))
        XCTAssertNil(PathSafety.resolveLink(entryPath: "a/link", target: "../../x"))
        XCTAssertNil(PathSafety.resolveLink(entryPath: "a/link", target: "/etc"))
    }

    func testValidateListing() {
        let entries = [
            ArchiveEntry(path: "ok/file"),
            ArchiveEntry(path: "ok/inner", isSymlink: true, symlinkTarget: "file"),
            ArchiveEntry(path: "bad", isSymlink: true, symlinkTarget: "../../outside"),
            ArchiveEntry(path: "../up"),
            ArchiveEntry(path: "hl", hardLinkTarget: "/etc/shadow"),
        ]
        let issues = PathSafety.validate(entries)
        XCTAssertEqual(issues.map { $0.path }, ["bad", "../up", "hl"])
        XCTAssertEqual(issues.map { $0.reason }, [.symlinkEscapes, .parentTraversal, .hardLinkEscapes])
    }

    func testVerifyTreeOnDisk() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("i7zip-verify-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("d"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("d/good").path, withDestinationPath: "../d")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("d/bad").path, withDestinationPath: "../../x")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("abs").path, withDestinationPath: "/tmp")
        let issues = PathSafety.verifyTree(root: root).map { $0.path }.sorted()
        XCTAssertEqual(issues, ["abs", "d/bad"])
    }

    func testUniqueNameAndFileNames() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("i7zip-unique-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data().write(to: dir.appendingPathComponent("a.tar.gz"))
        try Data().write(to: dir.appendingPathComponent("a 2.tar.gz"))
        XCTAssertEqual(PathSafety.uniqueName(for: dir.appendingPathComponent("a.tar.gz")).lastPathComponent, "a 3.tar.gz")
        XCTAssertEqual(PathSafety.uniqueName(for: dir.appendingPathComponent("folder")).lastPathComponent, "folder 2")
        XCTAssertTrue(PathSafety.isValidFileName("project backup"))
        XCTAssertFalse(PathSafety.isValidFileName("a/b"))
        XCTAssertFalse(PathSafety.isValidFileName(".."))
        XCTAssertFalse(PathSafety.isValidFileName(" "))
    }
}

final class ArgumentBuilderTests: XCTestCase {
    func testPasswordNeverInArgv() {
        let opts = CreateOptions(name: "x", format: .sevenZ, password: "s3cret", encryptFileNames: true)
        let a = ArgumentBuilder.create(output: "/o/x.7z", items: ["/i/a"], options: opts)
        XCTAssertFalse(a.contains { $0.contains("s3cret") })
        XCTAssertTrue(a.contains("-p"))
        XCTAssertTrue(a.contains("-mhe=on"))
        XCTAssertEqual(Array(a.suffix(3)), ["--", "/o/x.7z", "/i/a"])
    }

    func testCreateSwitches() {
        let zip = ArgumentBuilder.create(output: "o.zip", items: ["a"], options: CreateOptions(name: "o", format: .zip, level: .ultra, password: "p", volumes: .mb100))
        XCTAssertTrue(zip.contains("-tzip")); XCTAssertTrue(zip.contains("-mx=9")); XCTAssertTrue(zip.contains("-mem=AES256"))
        XCTAssertTrue(zip.contains("-v100m")); XCTAssertFalse(zip.contains("-mhe=on"))
        let tar = ArgumentBuilder.create(output: "o.tar", items: ["a"], options: CreateOptions(name: "o", format: .tar))
        XCTAssertFalse(tar.contains { $0.hasPrefix("-mx") }); XCTAssertFalse(tar.contains("-p"))
        let gz = ArgumentBuilder.create(output: "o.gz", items: ["a"], options: CreateOptions(name: "o", format: .gz))
        XCTAssertTrue(gz.contains("-tgzip")); XCTAssertFalse(gz.contains("-snl")); XCTAssertTrue(gz.contains("-mx=5"))
        let noNames = ArgumentBuilder.create(output: "o.7z", items: ["a"], options: CreateOptions(name: "o", password: "p", encryptFileNames: false))
        XCTAssertTrue(noNames.contains("-mhe=off"))
        XCTAssertEqual(VolumeSize.fat32.switchValue, "4095m")
    }

    func testReadCommandsHaveNoPasswordSwitch() {
        for a in [ArgumentBuilder.list(archive: "-x.7z"), ArgumentBuilder.test(archive: "a"), ArgumentBuilder.extract(archive: "a", output: "/o", items: ["-rf"])] {
            XCTAssertFalse(a.contains { $0.hasPrefix("-p") })
            let dd = a.firstIndex(of: "--")!
            XCTAssertTrue(a[..<dd].allSatisfy { $0.hasPrefix("-") || ["l", "t", "x"].contains($0) }, "user paths only after --")
        }
        XCTAssertTrue(ArgumentBuilder.extract(archive: "a", output: "/o").contains("-spd"), "no wildcard expansion of names")
    }

    func testValidation() {
        XCTAssertNil(CreateOptions(name: "ok", format: .zip, password: "Abc-123!").validationMessage)
        XCTAssertNotNil(CreateOptions(name: "ok", format: .zip, password: "pässword").validationMessage)
        XCTAssertNil(CreateOptions(name: "ok", format: .sevenZ, password: "pässword ✓").validationMessage)
        XCTAssertNotNil(CreateOptions(name: "ok", format: .tar, password: "x").validationMessage)
        XCTAssertNotNil(CreateOptions(name: "a/b").validationMessage)
        XCTAssertFalse(CreateOptions(name: "o", format: .zip, password: "p", encryptFileNames: true).effectiveEncryptNames)
    }

    func testClassify() {
        func r(_ code: Int32, _ out: String, cancelled: Bool = false) -> RunResult {
            RunResult(exitCode: code, stdout: Data(out.utf8), stderr: Data(), cancelled: cancelled)
        }
        XCTAssertNil(SevenZip.classify(r(0, "Everything is Ok"), passwordGiven: false))
        XCTAssertNil(SevenZip.classify(r(1, "WARNING: x"), passwordGiven: false))
        XCTAssertEqual(SevenZip.classify(r(2, "ERROR: Data Error in encrypted file. Wrong password? : a"), passwordGiven: true), .wrongPassword)
        XCTAssertEqual(SevenZip.classify(r(2, "Cannot open encrypted archive. Wrong password?"), passwordGiven: false), .passwordRequired)
        XCTAssertEqual(SevenZip.classify(r(255, "Enter password:\nBreak signaled"), passwordGiven: false), .passwordRequired)
        XCTAssertEqual(SevenZip.classify(r(255, "", cancelled: true), passwordGiven: false), .cancelled)
        XCTAssertEqual(SevenZip.classify(r(2, "ERROR: x.7z\nCan not open the file as archive"), passwordGiven: false), .failed(code: 2, message: "x.7z"))
        XCTAssertEqual(SevenZip.ignoredDangerousLinks(in: "ERROR: Dangerous link path was ignored : src/sub/link : ../a.txt"), ["src/sub/link"])
    }
}

final class FormatAndTreeTests: XCTestCase {
    func testFormatTable() {
        for n in ["a.7z", "a.ZIP", "a.rar", "a.tar.gz", "a.tgz", "a.iso", "a.dmg", "a.7z.001", "a.part1.rar", "a.xz", "a.bz2"] {
            XCTAssertTrue(FormatTable.isArchive(URL(fileURLWithPath: "/x/" + n)), n)
        }
        for n in ["a.txt", "a.swift", "folder"] { XCTAssertFalse(FormatTable.isArchive(URL(fileURLWithPath: "/x/" + n)), n) }
        XCTAssertEqual(FormatTable.displayName(forType: "7z"), "7-Zip")
        XCTAssertEqual(FormatTable.badge(forType: "Rar5"), "rar")
        XCTAssertEqual(CreateFormat.allCases.map { $0.rawValue }, ["7z", "zip", "tar", "gz", "xz"])
        XCTAssertEqual(CompressionLevel.allCases.map { $0.rawValue }, [0, 1, 3, 5, 7, 9])
        XCTAssertEqual(CompressionLevel.fromIndex(3), .normal)
    }

    func testBaseName() {
        XCTAssertEqual(ArchiveService.baseName(of: URL(fileURLWithPath: "/p/project-backup.7z")), "project-backup")
        XCTAssertEqual(ArchiveService.baseName(of: URL(fileURLWithPath: "/p/x.tar.gz")), "x")
        XCTAssertEqual(ArchiveService.baseName(of: URL(fileURLWithPath: "/p/v.7z.001")), "v")
        XCTAssertEqual(ArchiveService.baseName(of: URL(fileURLWithPath: "/p/v.part1.rar")), "v")
    }

    func testTreeSynthesizesFoldersAndTotals() {
        let t = ArchiveTree(entries: [
            ArchiveEntry(path: "src/a.swift", size: 10, packedSize: 4),
            ArchiveEntry(path: "src/sub/b.md", size: 5, packedSize: 2),
            ArchiveEntry(path: "README", size: 1, packedSize: 1),
        ])
        XCTAssertEqual(t.children(of: "").map { $0.name }, ["src", "README"], "folders first")
        XCTAssertEqual(t.node("src")?.size, 15)
        XCTAssertEqual(t.node("src")?.packedSize, 6)
        XCTAssertEqual(t.node("src")?.isDirectory, true)
        XCTAssertEqual(t.node("src")?.hasEntry, false)
        XCTAssertEqual(t.children(of: "src").map { $0.id }, ["src/sub", "src/a.swift"])
        XCTAssertEqual(t.descendants(of: "src").count, 3)
        XCTAssertEqual(t.search("B.MD").map { $0.id }, ["src/sub/b.md"])
        XCTAssertEqual(ArchiveTree.breadcrumb("src/sub"), ["src", "sub"])
    }

    func testTopMost() {
        XCTAssertEqual(ArchiveService.topMost(["a", "a/b", "c/d", "c"]).sorted(), ["a", "c"])
    }
}

/// Runs the shared end-to-end self-test with a real 7zz, if one is available
/// (set I7ZIP_7ZZ=/path/to/7zz). Skipped otherwise.
final class IntegrationTests: XCTestCase {
    func testSelfTestWithReal7zz() async throws {
        let env = ProcessInfo.processInfo.environment["I7ZIP_7ZZ"]
        guard let path = env, FileManager.default.isExecutableFile(atPath: path) else {
            throw XCTSkip("Set I7ZIP_7ZZ to a 7zz binary to run the integration self-test.")
        }
        let report = await SelfTest.run(sevenZip: SevenZip(executable: URL(fileURLWithPath: path))) { print($0) }
        XCTAssertTrue(report.ok, "failed: \(report.failed)")
        XCTAssertGreaterThan(report.passed.count, 50)
    }
}
