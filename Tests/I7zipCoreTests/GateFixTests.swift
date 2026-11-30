import XCTest
@testable import I7zipCore

/// In-memory xattrs, so the quarantine walk is testable anywhere.
final class MemoryXattrs: ExtendedAttributes, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: [String: Data]] = [:]
    /// errno to fail `set` with for a path, or nil to succeed.
    var failOn: (String) -> Int32? = { _ in nil }
    func value(_ name: String, at path: String) -> Data? { lock.lock(); defer { lock.unlock() }; return store[path]?[name] }
    func set(_ name: String, _ value: Data, at path: String) throws {
        if let code = failOn(path) { throw XattrError(path: path, code: code) }
        lock.lock(); defer { lock.unlock() }; store[path, default: [:]][name] = value
    }
}

final class QuarantineTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("i7zip-qtest-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("top/b/deeper"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("top/empty"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("top/f.txt"))
        try Data("y".utf8).write(to: dir.appendingPathComponent("top/b/deeper/g.command"))
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("top/b/link").path, withDestinationPath: "deeper/g.command")
        try Data("z".utf8).write(to: dir.appendingPathComponent("single.app"))
        try Data("archive".utf8).write(to: dir.appendingPathComponent("a.zip"))
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    let q = Data("0083;6566c0de;Safari;ABC".utf8)

    func testWalkCoversEveryItem() throws {
        let items = Quarantine.items(under: dir.appendingPathComponent("top")).map { String($0.dropFirst(dir.path.count + 1)) }
        XCTAssertEqual(Set(items), ["top", "top/f.txt", "top/empty", "top/b", "top/b/deeper", "top/b/deeper/g.command", "top/b/link"])
    }

    func testPropagateSetsSameValueOnEveryItem() throws {
        let xa = MemoryXattrs()
        try xa.set(Quarantine.attribute, q, at: dir.appendingPathComponent("a.zip").path)
        let roots = [dir.appendingPathComponent("top"), dir.appendingPathComponent("single.app")]
        let set = try Quarantine.propagate(from: dir.appendingPathComponent("a.zip"), to: roots, xattrs: xa)
        XCTAssertEqual(set.count, 8)
        XCTAssertEqual(Quarantine.missing(q, under: roots, xattrs: xa), [])
    }

    func testUnquarantinedArchiveAddsNothing() throws {
        let xa = MemoryXattrs()
        let set = try Quarantine.propagate(from: dir.appendingPathComponent("a.zip"), to: [dir.appendingPathComponent("top")], xattrs: xa)
        XCTAssertTrue(set.isEmpty)
        XCTAssertNil(xa.value(Quarantine.attribute, at: dir.appendingPathComponent("top/f.txt").path))
    }

    func testFailureOnRegularFileThrowsButSymlinkIsTolerated() throws {
        let xa = MemoryXattrs()
        xa.failOn = { $0.hasSuffix("/link") ? EIO : nil }
        XCTAssertNoThrow(try Quarantine.apply(q, to: [dir.appendingPathComponent("top")], xattrs: xa))
        xa.failOn = { $0.hasSuffix("g.command") ? EIO : nil }
        XCTAssertThrowsError(try Quarantine.apply(q, to: [dir.appendingPathComponent("top")], xattrs: xa))
    }

    func testSystemXattrsRoundTrip() throws {
        let xa = SystemExtendedAttributes()
        let p = dir.appendingPathComponent("top/f.txt").path
        do { try xa.set(Quarantine.attribute, q, at: p) } catch {
            #if os(macOS)
            XCTFail("setxattr failed: \(error)")
            #endif
            throw XCTSkip("no user xattrs on this filesystem")
        }
        XCTAssertEqual(xa.value(Quarantine.attribute, at: p), q)
        XCTAssertNil(xa.value(Quarantine.attribute, at: dir.appendingPathComponent("single.app").path))
    }
}

final class GateFixTests: XCTestCase {
    // M1
    func testStreamNames() {
        XCTAssertEqual(SltParser.streamName(forArchive: "/x/a.tar.xz"), "a.tar")
        XCTAssertEqual(SltParser.streamName(forArchive: "a.txz"), "a.tar")
        XCTAssertEqual(SltParser.streamName(forArchive: "a.tar.bz2"), "a.tar")
        XCTAssertEqual(SltParser.streamName(forArchive: "a.tbz2"), "a.tar")
        XCTAssertEqual(SltParser.streamName(forArchive: "a.TGZ"), "a.tar")
        XCTAssertEqual(SltParser.streamName(forArchive: "report.pdf.xz"), "report.pdf")
        XCTAssertEqual(SltParser.streamName(forArchive: "plain.bz2"), "plain")
    }

    func testNamelessStreamGetsAnEntry() {
        let out = """
        Listing archive: /t/a.tbz2

        --
        Path = /t/a.tbz2
        Type = bzip2

        ----------
        Size = 10240
        Packed Size = 180

        """
        let l = SltParser.parse(out)
        XCTAssertEqual(l.info.type, "bzip2")
        XCTAssertEqual(l.entries.map { $0.path }, ["a.tar"])
        XCTAssertEqual(l.entries.first?.size, 10240)
    }

    // L1
    func testLinkChainEscapingIsRefused() {
        let entries = [
            ArchiveEntry(path: "L1", isSymlink: true, symlinkTarget: "."),
            ArchiveEntry(path: "L2", isSymlink: true, symlinkTarget: "L1/.."),
            ArchiveEntry(path: "L3", isSymlink: true, symlinkTarget: "L2/.."),
            ArchiveEntry(path: "L3/x", size: 1),
        ]
        let issues = PathSafety.validate(entries)
        XCTAssertTrue(issues.contains { $0.path == "L2" && $0.reason == .symlinkEscapes }, "\(issues)")
        XCTAssertTrue(issues.contains { $0.path == "L3/x" }, "\(issues)")
    }

    func testBenignLinkChainIsAllowed() {
        let entries = [
            ArchiveEntry(path: "real", isDirectory: true),
            ArchiveEntry(path: "real/sub", isDirectory: true),
            ArchiveEntry(path: "lib", isSymlink: true, symlinkTarget: "real"),
            ArchiveEntry(path: "deep/l2", isSymlink: true, symlinkTarget: "../lib/sub"),
            ArchiveEntry(path: "lib/file", size: 1),
        ]
        XCTAssertEqual(PathSafety.validate(entries), [])
    }

    func testVerifyTreeFollowsRealChains() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("i7zip-chain-\(UUID().uuidString)/stage", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root.deletingLastPathComponent()) }
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("L1").path, withDestinationPath: ".")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("L2").path, withDestinationPath: "L1/..")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("ok").path, withDestinationPath: "L1")
        let issues = PathSafety.verifyTree(root: root)
        XCTAssertEqual(issues.map { $0.path }, ["L2"])
    }

    // L6 (duplicates)
    func testDuplicatePaths() {
        let e = [ArchiveEntry(path: "d", isDirectory: true), ArchiveEntry(path: "d/", isDirectory: true),
                 ArchiveEntry(path: "d/x", size: 1), ArchiveEntry(path: "d/x", size: 2),
                 ArchiveEntry(path: "D/Y", size: 1), ArchiveEntry(path: "d/y", size: 1)]
        XCTAssertEqual(PathSafety.duplicatePaths(e), ["d/x", "d/y"])
        XCTAssertTrue(ArgumentBuilder.extract(archive: "a", output: "/o").contains("-aou"), "never overwrite in staging")
        XCTAssertFalse(ArgumentBuilder.extract(archive: "a", output: "/o").contains("-aoa"))
    }

    // L7
    func testCreateExcludesPartialFolder() {
        let a = ArgumentBuilder.create(output: "/d/.i7zip-partial-1/x.7z", items: ["/d"], options: CreateOptions(name: "x"), exclude: [".i7zip-partial-1"])
        XCTAssertTrue(a.contains("-xr!.i7zip-partial-1"))
        XCTAssertLessThan(a.firstIndex(of: "-xr!.i7zip-partial-1")!, a.firstIndex(of: "--")!)
    }

    // L3
    func testCorruptArchiveMessagesAreReadable() {
        let trunc = "ERROR: /p/x.7z : /p/x.7z\nOpen ERROR: Cannot open the file as [7z] archive\n\nERRORS:\nUnexpected end of archive\n\nErrors: 1\n"
        let m = SevenZip.errorMessage(from: trunc)
        XCTAssertFalse(m.contains("/p/x.7z : /p/x.7z"))
        XCTAssertTrue(m.contains("incomplete"), m)
        let garbage = "ERROR: g.zip : g.zip\nOpen ERROR: Cannot open the file as [zip] archive\n\nERRORS:\nIs not archive\n"
        XCTAssertEqual(SevenZip.errorMessage(from: garbage), "This file isn’t an archive 7-Zip can read, or it is badly damaged.")
        XCTAssertEqual(SevenZip.errorMessage(from: "ERROR: CRC Failed : s/r.bin\n"), "CRC Failed : s/r.bin (the archive is damaged)")
    }

    // L2
    func testDefaultNames() {
        let f = [URL(fileURLWithPath: "/d/report.pdf")]
        XCTAssertEqual(CreateOptions.defaultName(forItems: f, isDirectory: false, format: .sevenZ), "report")
        XCTAssertEqual(CreateOptions.defaultName(forItems: f, isDirectory: false, format: .xz), "report.pdf")
        XCTAssertEqual(CreateOptions.defaultName(forItems: f, isDirectory: false, format: .gz), "report.pdf")
        XCTAssertEqual(CreateOptions.defaultName(forItems: [URL(fileURLWithPath: "/d/My Folder")], isDirectory: true, format: .zip), "My Folder")
        XCTAssertEqual(CreateOptions.defaultName(forItems: f + f, isDirectory: false, format: .zip), "Archive")
    }
}
