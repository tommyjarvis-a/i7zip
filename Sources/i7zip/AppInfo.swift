import Foundation

enum AppInfo {
    static let version = "0.1.0-alpha"
    static let author = "Steven Moran"
    static let copyright = "© 2026 Steven Moran"
    static let bundleID = "com.tommyjarvis.i7zip"
    static let sevenZipHome = URL(string: "https://www.7-zip.org")!
    static let sevenZipSource = URL(string: "https://www.7-zip.org/download.html")!
    static let sevenZipGitHub = URL(string: "https://github.com/ip7z/7zip")!
    static let lgpl = URL(string: "https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html")!

    /// The bundled 7zz (Contents/MacOS/7zz). `I7ZIP_7ZZ` overrides it for development.
    static var sevenZipURL: URL? {
        if let env = ProcessInfo.processInfo.environment["I7ZIP_7ZZ"], FileManager.default.isExecutableFile(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        if let url = Bundle.main.url(forAuxiliaryExecutable: "7zz"), FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("7zz")
        return FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : nil
    }

    /// Version of the bundled 7zz, written into Info.plist by packaging/build-macos.sh.
    static var sevenZipVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "I7zipSevenZipVersion") as? String) ?? "unknown"
    }

    static var thirdPartyNotices: String {
        if let url = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "txt"),
           let s = try? String(contentsOf: url, encoding: .utf8) {
            return s
        }
        return "THIRD-PARTY-NOTICES.txt is missing from this build. See https://www.7-zip.org/license.txt"
    }
}
