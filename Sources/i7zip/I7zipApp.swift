import AppKit
import SwiftUI
import I7zipCore

struct I7zipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("i7zip", id: "main") {
            ContentView()
                .environmentObject(model)
                .background(SelfTestUIHook().environmentObject(model))
        }
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unified)
        .commands { AppCommands(model: model) }

        Window("About i7zip", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Licenses / Acknowledgements", id: "licenses") {
            LicensesView()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About i7zip") { openWindow(id: "about") }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Archive…") { model.newArchiveWithPanel() }.keyboardShortcut("n")
            Button("Open…") { model.showOpenPanel() }.keyboardShortcut("o")
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Extract…") { model.extractWithPanel() }.keyboardShortcut("e").disabled(!model.hasArchive)
            Button("Test Archive") { model.testArchive() }.keyboardShortcut("t").disabled(!model.hasArchive)
            Button("Archive Info") { model.showInfo() }.keyboardShortcut("i").disabled(!model.hasArchive)
            Button("Close Archive") { model.closeArchive() }.keyboardShortcut("w", modifiers: [.command, .shift]).disabled(!model.hasArchive)
            Divider()
            Button("Install Finder Quick Actions…") { QuickActions.install() }
        }
        CommandGroup(replacing: .help) {
            Button("Licenses / Acknowledgements") { openWindow(id: "licenses") }
            Link("7-Zip Website", destination: AppInfo.sevenZipHome)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { AppModel.shared.handleOpen(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.cleanup() }
    }
}
