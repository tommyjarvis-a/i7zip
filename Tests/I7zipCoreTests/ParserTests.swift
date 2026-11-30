import XCTest
@testable import I7zipCore

final class SltParserTests: XCTestCase {
    let sample = """

    7-Zip (z) 26.06 (x64) : Copyright (c) 1999-2026 Igor Pavlov : 2026-11-06

    Scanning the drive for archives:
    1 file, 3000413 bytes (2931 KiB)

    Listing archive: plain.7z

    --
    Path = plain.7z
    Type = 7z
    Physical Size = 3000413
    Headers Size = 214
    Method = LZMA2:3m 7zAES
    Solid = +
    Blocks = 1

    ----------
    Path = src
    Size = 0
    Packed Size = 0
    Modified = 2026-11-29 20:03:25.5100249
    Attributes = D drwxr-xr-x
    CRC = 
    Encrypted = -
    Method = 
    Block = 

    Path = src/a = b.txt
    Size = 6
    Packed Size = 3000199
    Modified = 2026-11-29 20:03:25
    Attributes = A -rw-r--r--
    CRC = 363A3020
    Encrypted = +
    Method = LZMA2:3m 7zAES:19
    Block = 0

    Path = src/sub/link
    Size = 8
    Packed Size = 
    Modified = 2026-11-29 20:03:25.5220249
    Attributes = A lrwxrwxrwx
    CRC = E76F5A88
    Encrypted = -
    Method = LZMA2:3m
    Block = 0

    """

    func testArchiveInfo() {
        let l = SltParser.parse(sample)
        XCTAssertEqual(l.info.type, "7z")
        XCTAssertEqual(l.info.physicalSize, 3000413)
        XCTAssertEqual(l.info.solid, true)
        XCTAssertEqual(l.info.blocks, 1)
        XCTAssertTrue(l.isAES256)
    }

    func testEntries() {
        let l = SltParser.parse(sample)
        XCTAssertEqual(l.entries.count, 3)
        XCTAssertTrue(l.entries[0].isDirectory)
        XCTAssertEqual(l.entries[1].path, "src/a = b.txt", "value split on the first ' = ' only")
        XCTAssertEqual(l.entries[1].size, 6)
        XCTAssertEqual(l.entries[1].packedSize, 3000199)
        XCTAssertTrue(l.entries[1].isEncrypted)
        XCTAssertEqual(l.entries[1].crc, "363A3020")
        XCTAssertTrue(l.entries[2].isSymlink)
        XCTAssertFalse(l.entries[2].isDirectory)
        XCTAssertNil(l.entries[2].packedSize)
        XCTAssertNil(l.entries[2].symlinkTarget)
        XCTAssertTrue(l.anyEncrypted)
        XCTAssertEqual(l.totalSize, 14)
    }

    func testDate() throws {
        let d = try XCTUnwrap(SltParser.parseDate("2026-11-29 20:03:25.5"))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute, c.second], [2026, 11, 29, 20, 3, 25])
        XCTAssertNil(SltParser.parseDate("garbage"))
    }

    func testTarSymlinkAndSplitContainers() {
        let text = """
        --
        Path = v.7z.001
        Type = Split
        Volumes = 3
        ----
        Path = v.7z
        Size = 3000413
        --
        Path = v.7z
        Type = tar
        Physical Size = 10240

        ----------
        Path = src/sub/link
        Folder = -
        Size = 8
        Mode = lrwxrwxrwx
        Symbolic Link = ../a.txt
        Hard Link = 

        Path = dir
        Folder = +
        Size = 0
        Mode = drwxr-xr-x
        """
        let l = SltParser.parse(text)
        XCTAssertEqual(l.info.type, "tar")
        XCTAssertEqual(l.info.containers.first?["Type"], "Split")
        XCTAssertEqual(l.entries.count, 2)
        XCTAssertEqual(l.entries[0].symlinkTarget, "../a.txt")
        XCTAssertTrue(l.entries[0].isSymlink)
        XCTAssertNil(l.entries[0].hardLinkTarget)
        XCTAssertTrue(l.entries[1].isDirectory)
    }

    func testEmptyAndErrorOutput() {
        let l = SltParser.parse("\nERROR: enc.7z : Cannot open encrypted archive. Wrong password?\n")
        XCTAssertTrue(l.entries.isEmpty)
        XCTAssertEqual(l.info.type, "")
    }
}

final class ProgressParserTests: XCTestCase {
    func testFragments() {
        XCTAssertEqual(ProgressParser.parseFragment("  0%"), ProgressUpdate(percent: 0))
        XCTAssertEqual(ProgressParser.parseFragment(" 13% + big2.bin"), ProgressUpdate(percent: 13, operation: "+", currentFile: "big2.bin"))
        XCTAssertEqual(ProgressParser.parseFragment(" 45% 12 - src/a b.txt"), ProgressUpdate(percent: 45, fileCount: 12, operation: "-", currentFile: "src/a b.txt"))
        XCTAssertEqual(ProgressParser.parseFragment("100% 3"), ProgressUpdate(percent: 100, fileCount: 3))
        XCTAssertNil(ProgressParser.parseFragment("0M Scan"))
        XCTAssertNil(ProgressParser.parseFragment("   "))
        XCTAssertNil(ProgressParser.parseFragment("250%"))
    }

    func testStreamWithBackspacesAndSplitReads() {
        let p = ProgressParser()
        let raw = "  0M Scan\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}         \u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}  5% + big2.bin\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8} 13% + bi"
        var got = p.feed(raw)
        got += p.feed("g2.bin\u{8}\u{8}\u{8} 100%\n")
        XCTAssertEqual(got.map { $0.percent }, [5, 13, 100])
        XCTAssertEqual(got[1].currentFile, "big2.bin")
        XCTAssertEqual(p.last?.percent, 100)
    }

    func testStats() {
        let s = ProgressStats.compute(percent: 50, totalBytes: 1000, elapsed: 2)
        XCTAssertEqual(s.bytesDone, 500)
        XCTAssertEqual(s.bytesPerSecond, 250, accuracy: 0.001)
        XCTAssertEqual(s.remaining ?? -1, 2, accuracy: 0.001)
    }

    func testFormatting() {
        XCTAssertEqual(Formatting.bytes(400), "0.4 KB")
        XCTAssertEqual(Formatting.bytes(8_000), "8 KB")
        XCTAssertEqual(Formatting.bytes(52_400_000), "52.4 MB")
        XCTAssertEqual(Formatting.bytes(184_000_000), "184 MB")
        XCTAssertEqual(Formatting.duration(4), "0:04")
        XCTAssertEqual(Formatting.duration(3725), "1:02:05")
        XCTAssertEqual(Formatting.ratio(packed: 27, size: 100), "27%")
    }
}
