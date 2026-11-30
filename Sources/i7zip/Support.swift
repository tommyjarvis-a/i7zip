import AppKit
import Security
import UniformTypeIdentifiers
import I7zipCore

/// Native alerts (NSAlert) for errors, results and the overwrite prompt.
@MainActor
enum Alerts {
    static func error(_ title: String, _ error: Error) {
        let message: String
        if let e = error as? SevenZipError { message = e.description } else { message = error.localizedDescription }
        show(title, message, style: .warning)
    }

    static func info(_ title: String, _ message: String) { show(title, message, style: .informational) }
    static func warning(_ title: String, _ message: String) { show(title, message, style: .warning) }

    private static func show(_ title: String, _ message: String, style: NSAlert.Style) {
        // Let a closing sheet finish animating before the alert appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.alertStyle = style
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    /// The archive is quarantined but the destination can't store the tag (SMB,
    /// FAT, exFAT …). Cancel is the default (Return/Escape); true = Extract Anyway.
    static func confirmUntagged(destination: URL) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ArchiveService.untaggedPrompt
        alert.informativeText = "“\(destination.lastPathComponent)” is on a disk that can't store extended attributes, so apps and scripts from this downloaded archive wouldn't be checked by Gatekeeper when you open them."
        let cancel = alert.addButton(withTitle: "Cancel")          // first = default (safe)
        cancel.keyEquivalent = "\r"
        alert.addButton(withTitle: "Extract Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Replace / Keep Both / Skip, with "Apply to all". Returns nil to cancel.
    static func askConflict(_ info: ConflictInfo, creating: Bool = false) async -> ConflictDecision? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(info.name)” already exists in “\(info.existing.deletingLastPathComponent().lastPathComponent)”."
        alert.informativeText = creating
            ? "Replace it (the old one moves to the Trash), keep both, or cancel?"
            : "Replace it (the old \(info.existingIsDirectory ? "folder" : "item") moves to the Trash), keep both, or skip this item?"
        alert.addButton(withTitle: "Keep Both")   // first = default (safe)
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: creating ? "Cancel" : "Skip")
        if !creating {
            alert.addButton(withTitle: "Cancel")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Apply to all"
        }
        let response = alert.runModal()
        let all = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return ConflictDecision(.keepBoth, applyToAll: all)
        case .alertSecondButtonReturn: return ConflictDecision(.replace, applyToAll: all)
        case .alertThirdButtonReturn: return creating ? nil : ConflictDecision(.skip, applyToAll: all)
        default: return nil
        }
    }
}

/// Archive passwords saved with "Remember in Keychain" (generic passwords,
/// service com.tommyjarvis.i7zip.archive, account = archive path).
enum Keychain {
    static let service = "com.tommyjarvis.i7zip.archive"

    private static func query(_ url: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: url.standardizedFileURL.path]
    }

    static func password(for url: URL) -> String? {
        var q = query(url)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for url: URL) {
        let data = Data(password.utf8)
        let q = query(url)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "i7zip archive password"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            _ = SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func delete(for url: URL) { _ = SecItemDelete(query(url) as CFDictionary) }
}

/// Finder Quick Actions. The bundled .workflow services write the selected
/// paths (NUL-separated) to a private temp file and call
/// `open "i7zip://compress?list=<file>"` / `i7zip://extract?list=<file>`.
@MainActor
enum QuickActions {
    static let listPrefix = "i7zip-qa."

    /// Read and delete the list file. Only files we'd expect from the
    /// workflow (temp dir, i7zip-qa.* name, owned by this user) are accepted.
    static func readList(from url: URL) -> [URL]? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let listPath = comps.queryItems?.first(where: { $0.name == "list" })?.value else { return nil }
        let listURL = URL(fileURLWithPath: listPath).resolvingSymlinksInPath()
        guard listURL.lastPathComponent.hasPrefix(listPrefix) else { return nil }
        let tmpRoots = [FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path, "/private/tmp", "/private/var/folders"]
        guard tmpRoots.contains(where: { listURL.path.hasPrefix($0) }) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: listURL.path),
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let data = try? Data(contentsOf: listURL) else { return nil }
        try? FileManager.default.removeItem(at: listURL)
        return data.split(separator: 0).compactMap { chunk in
            let path = String(decoding: chunk, as: UTF8.self)
            return path.hasPrefix("/") ? URL(fileURLWithPath: path) : nil
        }
    }

    /// Copy the bundled workflows to ~/Library/Services.
    static func install() {
        guard let src = Bundle.main.resourceURL?.appendingPathComponent("QuickActions") else { return }
        let fm = FileManager.default
        let services = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services", isDirectory: true)
        do {
            try fm.createDirectory(at: services, withIntermediateDirectories: true)
            let workflows = try fm.contentsOfDirectory(atPath: src.path).filter { $0.hasSuffix(".workflow") }
            for w in workflows {
                let dest = services.appendingPathComponent(w)
                if fm.fileExists(atPath: dest.path) {
                    let a = NSAlert()
                    a.messageText = "Replace the installed “\((w as NSString).deletingPathExtension)” Quick Action?"
                    a.addButton(withTitle: "Replace")
                    a.addButton(withTitle: "Skip")
                    if a.runModal() != .alertFirstButtonReturn { continue }
                    try fm.trashItem(at: dest, resultingItemURL: nil)
                }
                try fm.copyItem(at: src.appendingPathComponent(w), to: dest)
            }
            Alerts.info("Quick Actions installed",
                        "Right-click files in Finder and choose Quick Actions › “Compress with i7zip” or “Extract with i7zip”. If they don't appear, turn them on in System Settings › General › Login Items & Extensions › Finder (or Keyboard › Keyboard Shortcuts › Services).")
        } catch {
            Alerts.error("Couldn’t install the Quick Actions", error)
        }
    }
}

/// File icons from NSWorkspace / UTType (cached per extension).
@MainActor
enum FileIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for node: ArchiveTree.Node) -> NSImage {
        let key = node.isDirectory ? "/folder" : (node.name as NSString).pathExtension.lowercased()
        if let i = cache[key] { return i }
        let type: UTType = node.isDirectory ? .folder : (UTType(filenameExtension: key) ?? .data)
        let img = NSWorkspace.shared.icon(for: type)
        img.size = NSSize(width: 16, height: 16)
        cache[key] = img
        return img
    }

    /// The small teal folio-with-clamp glyph for archives (from the app icon art).
    static var archiveGlyph: NSImage {
        if let i = cache["/archive"] { return i }
        let img: NSImage
        if let url = Bundle.main.url(forResource: "ArchiveGlyph", withExtension: "png"), let i = NSImage(contentsOf: url) {
            img = i
        } else {
            img = NSApp.applicationIconImage ?? NSImage()
        }
        img.size = NSSize(width: 16, height: 16)
        cache["/archive"] = img
        return img
    }
}
