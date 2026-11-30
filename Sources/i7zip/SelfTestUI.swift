import AppKit
import SwiftUI
import I7zipCore

/// `i7zip --selftest-ui`: launches the real app, then checks that the main
/// window, About, Licenses, the Create sheet, opening an archive and the
/// password sheet all work, printing PASS/FAIL lines and exiting.
struct SelfTestUIHook: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var model: AppModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task {
                guard CommandLine.arguments.contains("--selftest-ui") else { return }
                await SelfTestUI.run(openWindow: openWindow, model: model)
            }
    }
}

@MainActor
enum SelfTestUI {
    static func run(openWindow: OpenWindowAction, model: AppModel) async {
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
            print("FAIL selftest-ui: timed out")
            exit(3)
        }
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print("\(ok ? "PASS" : "FAIL") ui: \(name)")
            fflush(stdout)
            if !ok { failures += 1 }
        }
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func window(_ title: String) -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.title == title } }
        func mainWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.sheetParent == nil && !["About i7zip", "Licenses / Acknowledgements"].contains($0.title) && $0.frame.width >= 600 }
        }

        await pause(1.0)
        check("main window shown", mainWindow() != nil)
        check("bundled 7zz found", model.service != nil)
        check("empty state title", mainWindow()?.title == "i7zip")

        openWindow(id: "about")
        await pause(0.8)
        check("About window opens", window("About i7zip") != nil)
        openWindow(id: "licenses")
        await pause(0.8)
        check("Licenses window opens", window("Licenses / Acknowledgements") != nil)
        check("third-party notices bundled", AppInfo.thirdPartyNotices.contains("GNU LESSER GENERAL PUBLIC LICENSE") && AppInfo.thirdPartyNotices.contains("unRAR"))
        window("Licenses / Acknowledgements")?.close()
        window("About i7zip")?.close()
        mainWindow()?.makeKeyAndOrderFront(nil)
        await pause(0.4)

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("i7zip-ui-selftest-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("hello.txt")
        try? Data("hello\n".utf8).write(to: file)

        model.beginCreate(items: [file])
        await pause(1.0)
        check("Create Archive sheet shows", mainWindow()?.attachedSheet != nil)
        model.cancelCreate()
        await pause(0.8)
        check("Create Archive sheet closes", mainWindow()?.attachedSheet == nil)

        if let service = model.service {
            do {
                let plain = try await service.create(items: [file], options: CreateOptions(name: "ui-plain"), destinationDirectory: tmp, conflict: { _ in nil })
                model.openArchive(plain[0])
                await pause(1.2)
                check("archive opens in the window", model.hasArchive && model.rows.count == 1 && mainWindow()?.title == "ui-plain.7z")
                model.closeArchive()

                let secret = try await service.create(items: [file], options: CreateOptions(name: "ui-secret", password: "pw-ui-test", encryptFileNames: true),
                                                      destinationDirectory: tmp, conflict: { _ in nil })
                model.openArchive(secret[0])
                await pause(1.2)
                check("password sheet shows for encrypted names", model.activeSheet == .password && mainWindow()?.attachedSheet != nil)
                model.submitPassword("wrong-password", remember: false)
                await pause(1.2)
                check("wrong password keeps sheet with error", model.activeSheet == .password && model.passwordPrompt?.showError == true)
                model.submitPassword("pw-ui-test", remember: false)
                await pause(1.2)
                check("correct password opens archive", model.hasArchive && model.activeSheet == nil)
                model.closeArchive()
                model.forgetRecents(under: tmp)
            } catch {
                check("fixture archives (\(error))", false)
            }
        }

        print("SELFTEST-UI \(failures == 0 ? "OK" : "FAILED"): \(failures) failure(s)")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}
