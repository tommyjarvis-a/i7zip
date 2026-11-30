import Foundation
import I7zipCore

// Entry point. Headless modes run before any UI is created:
//   i7zip --selftest      end-to-end checks with the bundled 7zz (exit 0 = pass)
//   i7zip --version       print the version
// Everything else starts the SwiftUI app (`--selftest-ui` is handled inside it).

let arguments = CommandLine.arguments

if arguments.contains("--version") {
    print("i7zip \(AppInfo.version)")
    exit(0)
}

if arguments.contains("--selftest") {
    guard let exe = AppInfo.sevenZipURL else {
        print("FAIL bundled 7zz not found next to the app binary")
        exit(2)
    }
    print("i7zip \(AppInfo.version) self-test, 7zz at \(exe.path)")
    final class Outcome: @unchecked Sendable { var ok = false }
    let outcome = Outcome()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let report = await SelfTest.run(sevenZip: SevenZip(executable: exe)) { line in
            print(line)
            fflush(stdout)
        }
        outcome.ok = report.ok
        done.signal()
    }
    done.wait()
    exit(outcome.ok ? 0 : 1)
}

MainActor.assumeIsolated {
    I7zipApp.main()
}
