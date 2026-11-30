import Foundation

/// A single progress update parsed from 7zz `-bsp1` output.
public struct ProgressUpdate: Equatable, Sendable {
    public var percent: Int
    public var fileCount: Int?
    /// Operation marker 7zz prints before the file name: "+" add, "-" extract, "T" test, "U" update, "=" copy, "R" rename, "D" delete.
    public var operation: Character?
    public var currentFile: String?

    public init(percent: Int, fileCount: Int? = nil, operation: Character? = nil, currentFile: String? = nil) {
        self.percent = percent; self.fileCount = fileCount; self.operation = operation; self.currentFile = currentFile
    }
}

/// Incremental parser for 7zz `-bsp1` progress lines.
///
/// 7zz redraws its progress line in place: it writes e.g. ` 13% + big.bin`,
/// then a run of backspaces, spaces and backspaces before the next state.
/// The stream is split on `\b`, `\r` and `\n`; each non-blank fragment is a
/// candidate status. Fragments may arrive split across reads, so the parser
/// keeps the unterminated tail.
public final class ProgressParser {
    private var tail = ""
    public private(set) var last: ProgressUpdate?

    public init() {}

    /// Feed raw bytes; returns updates in order.
    public func feed(_ data: Data) -> [ProgressUpdate] {
        feed(String(decoding: data, as: UTF8.self))
    }

    public func feed(_ text: String) -> [ProgressUpdate] {
        var buffer = tail + text
        var out: [ProgressUpdate] = []
        // Keep the trailing fragment (after the last separator) for the next feed.
        let seps: Set<Character> = ["\u{8}", "\r", "\n"]
        if let lastSep = buffer.lastIndex(where: { seps.contains($0) }) {
            tail = String(buffer[buffer.index(after: lastSep)...])
            buffer = String(buffer[...lastSep])
        } else {
            tail = buffer
            return []
        }
        for frag in buffer.split(whereSeparator: { seps.contains($0) }) {
            if let u = ProgressParser.parseFragment(String(frag)) {
                out.append(u)
                last = u
            }
        }
        return out
    }

    /// Flush the unterminated tail (call at process exit).
    public func finish() -> [ProgressUpdate] {
        defer { tail = "" }
        if let u = ProgressParser.parseFragment(tail) { last = u; return [u] }
        return []
    }

    /// Parse one fragment: `NN%`, `NN% 12`, `NN% + name`, `NN% 12 - dir/name`.
    public static func parseFragment(_ fragment: String) -> ProgressUpdate? {
        let s = fragment.trimmingCharacters(in: .whitespaces)
        guard let pct = s.firstIndex(of: "%") else { return nil }
        guard let percent = Int(s[s.startIndex..<pct]), (0...100).contains(percent) else { return nil }
        var rest = s[s.index(after: pct)...].drop(while: { $0 == " " })
        var count: Int? = nil
        // optional file counter
        let digits = rest.prefix(while: { $0.isNumber })
        if !digits.isEmpty, rest.dropFirst(digits.count).first.map({ $0 == " " }) ?? true {
            count = Int(digits)
            rest = rest.dropFirst(digits.count).drop(while: { $0 == " " })
        }
        var op: Character? = nil
        var file: String? = nil
        if let c = rest.first, "+-TU=RDA.".contains(c), rest.dropFirst().first == " " {
            op = c
            let name = rest.dropFirst(2)
            file = name.isEmpty ? nil : String(name)
        } else if !rest.isEmpty {
            file = String(rest)
        }
        return ProgressUpdate(percent: percent, fileCount: count, operation: op, currentFile: file)
    }
}

/// Derived numbers for the progress sheet.
public struct ProgressStats: Sendable, Equatable {
    public var fraction: Double
    public var bytesDone: UInt64
    public var bytesTotal: UInt64
    public var bytesPerSecond: Double
    public var elapsed: TimeInterval
    public var remaining: TimeInterval?

    public static func compute(percent: Int, totalBytes: UInt64, elapsed: TimeInterval) -> ProgressStats {
        let f = Double(max(0, min(100, percent))) / 100.0
        let done = UInt64(Double(totalBytes) * f)
        let speed = elapsed > 0.05 ? Double(done) / elapsed : 0
        var remaining: TimeInterval? = nil
        if f > 0.01, elapsed > 0.2 { remaining = elapsed * (1 - f) / f }
        return ProgressStats(fraction: f, bytesDone: done, bytesTotal: totalBytes, bytesPerSecond: speed, elapsed: elapsed, remaining: remaining)
    }
}

public enum Formatting {
    /// Decimal (Finder-style) sizes: "52.4 MB", "8 KB", "0.4 KB".
    public static func bytes(_ n: UInt64) -> String {
        let d = Double(n)
        if n < 1000 { return n == 0 ? "0 KB" : String(format: "%.1f KB", d / 1000).replacingOccurrences(of: ".0 KB", with: " KB") }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var v = d / 1000
        var i = 0
        while v >= 1000, i < units.count - 1 { v /= 1000; i += 1 }
        if i == 0 { return String(format: "%.0f KB", v) }
        return String(format: v >= 100 ? "%.0f %@" : "%.1f %@", v, units[i])
    }

    public static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded()))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    public static func ratio(packed: UInt64, size: UInt64) -> String {
        guard size > 0 else { return "—" }
        return "\(Int((Double(packed) / Double(size) * 100).rounded()))%"
    }
}
