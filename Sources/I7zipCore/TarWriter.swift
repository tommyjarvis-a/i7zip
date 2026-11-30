import Foundation

/// Minimal ustar writer used only to build hostile test fixtures (entries
/// with "..", absolute paths and escaping symlinks) that 7zz itself would
/// never create.
public struct TarWriter {
    public enum Kind { case file(Data), directory, symlink(String) }
    private var data = Data()

    public init() {}

    public mutating func add(_ name: String, _ kind: Kind) {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ s: String, _ offset: Int, _ len: Int) {
            let b = Array(s.utf8.prefix(len))
            for (i, c) in b.enumerated() { header[offset + i] = c }
        }
        func octal(_ v: Int, _ offset: Int, _ len: Int) {
            put(String(format: "%0\(len - 1)o", v), offset, len - 1)
        }
        var body = Data()
        var type: Character = "0"
        var mode = 0o644
        var linkName = ""
        switch kind {
        case .file(let d): body = d
        case .directory: type = "5"; mode = 0o755
        case .symlink(let t): type = "2"; mode = 0o777; linkName = t
        }
        put(name, 0, 100)
        octal(mode, 100, 8)
        octal(0, 108, 8)
        octal(0, 116, 8)
        octal(body.count, 124, 12)
        octal(1_700_000_000, 136, 12)
        for i in 148..<156 { header[i] = 0x20 }
        header[156] = UInt8(type.asciiValue!)
        put(linkName, 157, 100)
        put("ustar", 257, 6)
        put("00", 263, 2)
        let sum = header.reduce(0) { $0 + Int($1) }
        put(String(format: "%06o", sum), 148, 6)
        header[154] = 0; header[155] = 0x20
        data.append(contentsOf: header)
        data.append(body)
        let pad = (512 - body.count % 512) % 512
        data.append(Data(count: pad))
    }

    public func finish() -> Data {
        var d = data
        d.append(Data(count: 1024))
        return d
    }
}
