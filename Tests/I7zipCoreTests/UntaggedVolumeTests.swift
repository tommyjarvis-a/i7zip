import XCTest
@testable import I7zipCore

/// N2: a quarantined archive extracted to a volume that can't hold xattrs.
/// The volume is simulated through ExtendedAttributes (MemoryXattrs.failOn).
final class UntaggedVolumeTests: XCTestCase {
    let q = Data("0083;6566c0de;Safari;N2".utf8)
    var root: URL!
    var dest: URL!
    var archive: URL!

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func hit() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("i7zip-n2-\(UUID().uuidString)", isDirectory: true)
        dest = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        archive = root.appendingPathComponent("download.tar")
        var w = TarWriter()
        w.add("top/", .directory)
        w.add("top/run.command", .file(Data("echo hi\n".utf8)))
        w.add("top/sub/deep.txt", .file(Data("deep\n".utf8)))
        w.add("second.txt", .file(Data("2\n".utf8)))
        try w.finish().write(to: archive)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: probe / decision path (no 7zz needed)

    func testProbeClassifiesErrno() throws {
        for code in [ENOTSUP, EOPNOTSUPP, EPERM] {
            let xa = MemoryXattrs(); xa.failOn = { _ in code }
            XCTAssertEqual(try Quarantine.probe(q, in: dest, xattrs: xa), .unsupported(errno: code))
        }
        let ok = MemoryXattrs()
        XCTAssertEqual(try Quarantine.probe(q, in: dest, xattrs: ok), .supported)
        let io = MemoryXattrs(); io.failOn = { _ in EIO }
        XCTAssertThrowsError(try Quarantine.probe(q, in: dest, xattrs: io)) { XCTAssertEqual(($0 as? XattrError)?.code, EIO) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [], "probe file removed")
        XCTAssertTrue(XattrError(path: "", code: EPERM).meansUnsupportedVolume)
        XCTAssertFalse(XattrError(path: "", code: EACCES).meansUnsupportedVolume)
    }

    // MARK: through ArchiveService.extract with the real 7zz

    func service(failing code: Int32?) throws -> (ArchiveService, MemoryXattrs) {
        guard let path = ProcessInfo.processInfo.environment["I7ZIP_7ZZ"] else { throw XCTSkip("set I7ZIP_7ZZ to run") }
        let xa = MemoryXattrs()
        try xa.set(Quarantine.attribute, q, at: archive.path) // the download is quarantined
        let destPath = dest.path
        xa.failOn = { p in p.hasPrefix(destPath) ? code : nil } // the destination volume refuses
        return (ArchiveService(sevenZip: SevenZip(executable: URL(fileURLWithPath: path)), xattrs: xa), xa)
    }

    func testCancelLeavesNothingWritten() async throws {
        for code in [ENOTSUP, EPERM] {
            let (svc, _) = try service(failing: code)
            let asked = Counter()
            let opened = try await svc.open(archive)
            do {
                _ = try await svc.extract(opened, password: nil, destination: dest, conflict: { _ in ConflictDecision(.keepBoth) },
                                          untaggedVolume: { _ in asked.hit(); return false })
                XCTFail("expected cancel")
            } catch SevenZipError.cancelled {}
            XCTAssertEqual(asked.count, 1, "asked once (errno \(code))")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [], "nothing written (errno \(code))")
        }
    }

    func testExtractAnywayExtractsUntaggedAndLogsOnce() async throws {
        for code in [EPERM, ENOTSUP] {
            let (svc, xa) = try service(failing: code)
            let asked = Counter()
            let logged = Counter()
            let previous = ArchiveService.diagnostics
            ArchiveService.diagnostics = { line in
                logged.hit()
                XCTAssertTrue(line.contains("without quarantine tags"))
            }
            defer { ArchiveService.diagnostics = previous }
            let d = dest.appendingPathComponent("e\(code)", isDirectory: true)
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            let r = try await svc.extract(try await svc.open(archive), password: nil, destination: d, conflict: { _ in ConflictDecision(.keepBoth) },
                                          untaggedVolume: { _ in asked.hit(); return true })
            XCTAssertEqual(asked.count, 1)
            XCTAssertEqual(logged.count, 1)
            XCTAssertTrue(r.untagged)
            XCTAssertFalse(r.warnings.isEmpty)
            let items = r.extracted.flatMap { Quarantine.items(under: $0) }
            XCTAssertGreaterThanOrEqual(items.count, 5, "\(items)")
            XCTAssertTrue(items.allSatisfy { xa.value(Quarantine.attribute, at: $0) == nil })
            XCTAssertEqual(try? String(contentsOf: d.appendingPathComponent("download/top/sub/deep.txt"), encoding: .utf8), "deep\n")
        }
    }

    func testOtherErrnoStillFailsClosed() async throws {
        let (svc, _) = try service(failing: EIO)
        let asked = Counter()
        do {
            _ = try await svc.extract(try await svc.open(archive), password: nil, destination: dest, conflict: { _ in ConflictDecision(.keepBoth) },
                                      untaggedVolume: { _ in asked.hit(); return true })
            XCTFail("expected failure")
        } catch let e as XattrError {
            XCTAssertEqual(e.code, EIO)
        }
        XCTAssertEqual(asked.count, 0, "not offered for other errors")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [])
    }

    func testNoResolverRefusesWithClearMessage() async throws {
        let (svc, _) = try service(failing: ENOTSUP)
        do {
            _ = try await svc.extract(try await svc.open(archive), password: nil, destination: dest, conflict: { _ in ConflictDecision(.keepBoth) })
            XCTFail("expected refusal")
        } catch SevenZipError.invalidRequest(let m) {
            XCTAssertEqual(m, ArchiveService.untaggedRefused)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [])
    }

    func testProbePassesButVolumeRefusesLaterStillAsksOnce() async throws {
        let (svc, xa) = try service(failing: nil)
        let destPath = dest.path
        // Probe file succeeds; real items fail with ENOTSUP.
        xa.failOn = { p in p.hasPrefix(destPath) && !p.contains(".i7zip-xattr-probe-") ? ENOTSUP : nil }
        let asked = Counter()
        do {
            _ = try await svc.extract(try await svc.open(archive), password: nil, destination: dest, conflict: { _ in ConflictDecision(.keepBoth) },
                                      untaggedVolume: { _ in asked.hit(); return false })
            XCTFail("expected cancel")
        } catch SevenZipError.cancelled {}
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), [], "staging removed, nothing moved")
    }

    func testUntaggedPromptText() {
        XCTAssertEqual(ArchiveService.untaggedPrompt, "This location can't keep macOS's downloaded-file safety tag. Extract anyway?")
    }
}
