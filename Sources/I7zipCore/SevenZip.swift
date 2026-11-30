import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public enum SevenZipError: Error, Equatable, CustomStringConvertible {
    case executableMissing(String)
    case passwordRequired
    case wrongPassword
    case cancelled
    case unsafeEntries([UnsafeEntry])
    case invalidRequest(String)
    case failed(code: Int32, message: String)

    public var description: String {
        switch self {
        case .executableMissing(let p): return "The bundled 7zz was not found at \(p)."
        case .passwordRequired: return "This archive needs a password."
        case .wrongPassword: return "Incorrect password."
        case .cancelled: return "Cancelled."
        case .unsafeEntries(let list):
            let shown = list.prefix(8).map { "• \($0.path) (\($0.reason.rawValue))" }.joined(separator: "\n")
            return "i7zip refused to extract this archive because it contains \(list.count) unsafe entr\(list.count == 1 ? "y" : "ies"):\n\(shown)\(list.count > 8 ? "\n…" : "")"
        case .invalidRequest(let m): return m
        case .failed(let code, let m): return m.isEmpty ? "7-Zip failed (exit code \(code))." : m
        }
    }
}

/// Controls a running 7zz process: pause (SIGSTOP), resume (SIGCONT) and
/// cancel (SIGINT, then SIGTERM, then SIGKILL).
public final class SevenZipJob: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var _cancelled = false
    private var _paused = false

    public init() {}

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    public var isPaused: Bool { lock.lock(); defer { lock.unlock() }; return _paused }

    func attach(_ p: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        process = p
        return !_cancelled
    }

    func detach() { lock.lock(); process = nil; lock.unlock() }

    public func pause() {
        lock.lock(); defer { lock.unlock() }
        guard let p = process, p.isRunning, !_paused else { return }
        _ = p.suspend(); _paused = true
    }

    public func resume() {
        lock.lock(); defer { lock.unlock() }
        guard let p = process, _paused else { return }
        _ = p.resume(); _paused = false
    }

    public func cancel() {
        lock.lock()
        _cancelled = true
        let p = process
        if let p = p, _paused { _ = p.resume(); _paused = false }
        lock.unlock()
        guard let proc = p, proc.isRunning else { return }
        // SIGINT lets 7zz stop cleanly and delete its own temporary output.
        proc.interrupt()
        let pid = proc.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if proc.isRunning { proc.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if proc.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}

public struct RunResult: Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var cancelled: Bool
    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
    public var combinedText: String { stdoutText + "\n" + stderrText }
}

/// Runs the bundled 7zz through Foundation's Process.
public struct SevenZip: Sendable {
    public let executable: URL

    public init(executable: URL) {
        self.executable = executable
        SevenZip.ignoreSIGPIPE
    }

    /// Writing a password to a 7zz that already exited must not kill the app.
    private static let ignoreSIGPIPE: Void = { signal(SIGPIPE, SIG_IGN); return () }()

    static var utf8Locale: String {
        #if os(macOS)
        return "en_US.UTF-8"
        #else
        return "C.UTF-8"
        #endif
    }

    /// Run 7zz. `password` is written to stdin (never argv, never logged).
    public func run(_ args: [String], password: String? = nil, workingDirectory: URL? = nil,
                    job: SevenZipJob? = nil, onProgress: (@Sendable (ProgressUpdate) -> Void)? = nil) async throws -> RunResult {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw SevenZipError.executableMissing(executable.path)
        }
        if let p = password, p.contains("\n") || p.contains("\r") {
            throw SevenZipError.invalidRequest("Passwords can't contain line breaks.")
        }
        let exe = executable
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RunResult, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let r = try SevenZip.runBlocking(exe: exe, args: args, password: password, cwd: workingDirectory, job: job, onProgress: onProgress)
                    cont.resume(returning: r)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    static func runBlocking(exe: URL, args: [String], password: String?, cwd: URL?, job: SevenZipJob?,
                            onProgress: (@Sendable (ProgressUpdate) -> Void)?) throws -> RunResult {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        if let cwd = cwd { p.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = utf8Locale
        env["LANG"] = utf8Locale
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        if let job = job, !job.attach(p) { throw SevenZipError.cancelled }
        defer { job?.detach() }
        try p.run()

        // Answer the password prompt over stdin, then close it. With no
        // password, stdin is closed at once so a prompt fails fast instead
        // of hanging. `-p` (create/update) may ask twice (enter + verify).
        let input = inPipe.fileHandleForWriting
        if let pw = password, !pw.isEmpty {
            let line = pw + "\n"
            let payload = ArgumentBuilder.usesPasswordFlag(args) ? line + line : line
            try? input.write(contentsOf: Data(payload.utf8))
        }
        try? input.close()

        let group = DispatchGroup()
        let outData = DataBox(), errData = DataBox()
        let parser = ProgressParser()
        group.enter()
        DispatchQueue.global().async {
            let h = outPipe.fileHandleForReading
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                outData.data.append(chunk)
                if let cb = onProgress { for u in parser.feed(chunk) { cb(u) } }
            }
            if let cb = onProgress { for u in parser.finish() { cb(u) } }
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            let h = errPipe.fileHandleForReading
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                errData.data.append(chunk)
            }
            group.leave()
        }
        p.waitUntilExit()
        group.wait()
        return RunResult(exitCode: p.terminationStatus, stdout: outData.data, stderr: errData.data, cancelled: job?.isCancelled ?? false)
    }

    /// Map a finished run to an error, or nil on success (exit 0, or exit 1 = warnings).
    public static func classify(_ r: RunResult, passwordGiven: Bool) -> SevenZipError? {
        if r.cancelled { return .cancelled }
        let text = r.combinedText
        if text.contains("Wrong password") || text.contains("Can not open encrypted archive") || text.contains("Cannot open encrypted archive") {
            return passwordGiven ? .wrongPassword : .passwordRequired
        }
        if !passwordGiven && (text.contains("Enter password") || text.contains("Break signaled")) && r.exitCode != 0 {
            return .passwordRequired
        }
        if r.exitCode == 0 || r.exitCode == 1 { return nil }
        return .failed(code: r.exitCode, message: errorMessage(from: text))
    }

    /// The meaningful error lines from 7zz output, in plain words where possible.
    public static func errorMessage(from text: String) -> String {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var picked: [String] = []
        func add(_ raw: String) {
            let parts = raw.components(separatedBy: " : ")
            // "ERROR: /path/x.7z : /path/x.7z" says nothing; the details follow in ERRORS:.
            if parts.count == 2 && parts[0] == parts[1] { return }
            let msg = friendly(raw)
            if !msg.isEmpty && !picked.contains(msg) { picked.append(msg) }
        }
        var takeNext = false
        var inBlock = false
        for l in lines {
            if l == "ERRORS:" || l == "WARNINGS:" { inBlock = true; continue }
            if inBlock {
                if l.isEmpty || l.hasPrefix("Errors:") || l.hasPrefix("Warnings:") { inBlock = false } else { add(l) }
                continue
            }
            if l.hasPrefix("ERROR:") || l.hasPrefix("System ERROR:") || l.hasPrefix("Open ERROR:") || l.hasPrefix("WARNING:") || l.hasPrefix("Command Line Error:") {
                let rest = l.drop(while: { $0 != ":" }).dropFirst().trimmingCharacters(in: .whitespaces)
                if rest.isEmpty { takeNext = true } else { add(rest) }
                continue
            }
            if takeNext && !l.isEmpty { add(l); takeNext = false }
        }
        return picked.prefix(6).joined(separator: "\n")
    }

    /// 7zz's terse phrases → something a person can act on.
    static func friendly(_ line: String) -> String {
        let l = line.lowercased()
        if l == "is not archive" || l.hasPrefix("cannot open the file as") || l.hasSuffix(": cannot open the file as archive") {
            return "This file isn’t an archive 7-Zip can read, or it is badly damaged."
        }
        if l == "unexpected end of archive" { return "The archive is incomplete: it was cut short, or a volume is missing." }
        if l.hasPrefix("missing volume") { return "A volume of this split archive is missing." }
        if l.hasPrefix("headers error") { return "The archive’s headers are damaged." }
        if l.hasPrefix("data error") || l.hasPrefix("crc failed") { return line + " (the archive is damaged)" }
        return line
    }

    /// "Dangerous link path was ignored : src/sub/link : ../a.txt" → ["src/sub/link"]
    public static func ignoredDangerousLinks(in text: String) -> [String] {
        var out: [String] = []
        for l in text.components(separatedBy: .newlines) where l.contains("Dangerous link path was ignored") {
            let parts = l.components(separatedBy: " : ")
            if parts.count >= 2 { out.append(parts[1]) }
        }
        return out
    }

    /// The first line of `7zz` with no arguments: "7-Zip (z) 26.06 (arm64) : …"
    public func versionBanner() -> String? {
        guard let r = try? SevenZip.runBlocking(exe: executable, args: [], password: nil, cwd: nil, job: nil, onProgress: nil) else { return nil }
        return r.stdoutText.components(separatedBy: .newlines).first { $0.hasPrefix("7-Zip") }
    }
}

/// Mutable buffer filled by one reader thread and read after it finishes.
final class DataBox: @unchecked Sendable {
    var data = Data()
}
