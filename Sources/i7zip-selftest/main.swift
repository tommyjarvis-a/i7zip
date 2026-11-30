import Foundation
import I7zipCore

// Runs the shared self-test against a 7zz binary:
//   i7zip-selftest /path/to/7zz
let path = CommandLine.arguments.dropFirst().first ?? ProcessInfo.processInfo.environment["I7ZIP_7ZZ"] ?? "7zz"
let sz = SevenZip(executable: URL(fileURLWithPath: path))
let sem = DispatchSemaphore(value: 0)
final class Box: @unchecked Sendable { var ok = false }
let box = Box()
Task.detached {
    let report = await SelfTest.run(sevenZip: sz) { print($0); fflush(stdout) }
    box.ok = report.ok
    sem.signal()
}
sem.wait()
exit(box.ok ? 0 : 1)
