import AppKit
import SwiftUI
import UniformTypeIdentifiers
import I7zipCore

/// State shown by the progress sheet.
struct ProgressState: Equatable {
    var title: String
    var status: String
    var percent: Int = 0
    var currentFile: String?
    var totalBytes: UInt64
    var outputBytes: UInt64?
    var started = Date()
    var paused = false
    var pausedSince: Date?
    var pausedTotal: TimeInterval = 0
    /// Ratio is meaningful for compression only.
    var showsRatio = false

    func elapsed(at now: Date) -> TimeInterval {
        let pausedNow = pausedSince.map { now.timeIntervalSince($0) } ?? 0
        return max(0, now.timeIntervalSince(started) - pausedTotal - pausedNow)
    }
}

struct PasswordPrompt: Equatable {
    var archiveName: String
    var isAES: Bool
    var showError = false
    /// Bumped on each wrong attempt to trigger the shake.
    var attempts = 0
}

enum VolumeChoice: String, CaseIterable, Identifiable {
    case none, mb100, mb700, fat32, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "None"
        case .mb100: return "100 MB"
        case .mb700: return "700 MB"
        case .fat32: return "4 GB (FAT32)"
        case .custom: return "Custom…"
        }
    }
}

struct CreateDraft: Equatable {
    var items: [URL]
    var name: String
    var format: CreateFormat = .sevenZ
    var levelIndex: Double = Double(CompressionLevel.normal.index)
    var password = ""
    var verify = ""
    var encryptNames = true
    var volumeChoice: VolumeChoice = .none
    var customMB = "1000"
    var itemIsDirectory = false
    var destination: URL

    init(items: [URL], name: String, itemIsDirectory: Bool = false, destination: URL) {
        self.items = items; self.name = name; self.itemIsDirectory = itemIsDirectory; self.destination = destination
    }

    /// Switching to/from gz or xz swaps the default name (keeps "report.pdf" for xz) unless the user typed one.
    mutating func formatChanged(from old: CreateFormat, to new: CreateFormat) {
        if name == CreateOptions.defaultName(forItems: items, isDirectory: itemIsDirectory, format: old) {
            name = CreateOptions.defaultName(forItems: items, isDirectory: itemIsDirectory, format: new)
        }
    }

    var level: CompressionLevel { CompressionLevel.fromIndex(Int(levelIndex.rounded())) }
    var volumes: VolumeSize {
        switch volumeChoice {
        case .none: return .none
        case .mb100: return .mb100
        case .mb700: return .mb700
        case .fat32: return .fat32
        case .custom: return .custom(megabytes: Int(customMB.trimmingCharacters(in: .whitespaces)) ?? 0)
        }
    }
    var options: CreateOptions {
        CreateOptions(name: name.trimmingCharacters(in: .whitespaces), format: format, level: level,
                      password: password.isEmpty ? nil : password, encryptFileNames: encryptNames, volumes: volumes)
    }
    var encryptNamesEnabled: Bool { format.supportsEncryptedNames && !password.isEmpty }

    /// Why Create is disabled, if it is.
    var problem: String? {
        if items.isEmpty { return "Nothing to compress." }
        if format.singleFileOnly {
            var dir: ObjCBool = false
            if items.count != 1 || !FileManager.default.fileExists(atPath: items[0].path, isDirectory: &dir) || dir.boolValue {
                return "gzip and xz wrap a single file only. Choose 7z, zip or tar for folders or several items."
            }
        }
        if !password.isEmpty && password != verify { return "The passwords don't match." }
        return options.validationMessage
    }
}

enum ActiveSheet: String, Identifiable {
    case create, progress, password, info
    var id: String { rawValue }
}

/// Main-window state and every user action. One instance (`shared`) backs
/// the single main window, the Dock/Finder open handler and Quick Actions.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // Archive
    @Published private(set) var archive: OpenedArchive?
    @Published private(set) var tree: ArchiveTree?
    @Published var currentFolder: String = ""
    @Published var selection = Set<String>()
    @Published var searchText = ""
    private(set) var archivePassword: String?

    // Presentation
    @Published var activeSheet: ActiveSheet?
    @Published var progress: ProgressState?
    @Published var passwordPrompt: PasswordPrompt?
    @Published var createDraft: CreateDraft?
    @Published var dropTargeted = false
    @Published private(set) var recents: [URL] = []

    private var currentJob: SevenZipJob?
    private var pending: PendingAction?
    private var rememberPassword = false
    private var quickExtractQueue: [URL] = []

    enum PendingAction {
        case open(URL, extractNextTo: Bool)
        case extract(selection: [String]?, destination: URL, quick: Bool)
        case test
        case add([URL])
    }

    let service: ArchiveService?

    init() {
        if let exe = AppInfo.sevenZipURL {
            service = ArchiveService(sevenZip: SevenZip(executable: exe))
            ArchiveService.diagnostics = { line in NSLog("%@", line) }
        } else {
            service = nil
        }
        recents = (UserDefaults.standard.stringArray(forKey: "recents") ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var isBusy: Bool { currentJob != nil }
    var hasArchive: Bool { archive != nil }
    var canAddToArchive: Bool {
        guard let a = archive else { return false }
        return a.tempDirectory == nil && a.listing.info.containers.isEmpty && FormatTable.canUpdate(type: a.listing.info.type)
    }

    // MARK: Derived display values

    var windowTitle: String { archive?.displayName ?? "i7zip" }
    var windowSubtitle: String {
        guard let a = archive else { return "Powered by 7-Zip" }
        var parts = [FormatTable.displayName(forType: a.outerType ?? a.listing.info.type)]
        if a.outerType != nil { parts = ["tar · " + FormatTable.displayName(forType: a.outerType!)] }
        if a.needsPassword { parts.append(a.listing.isAES256 ? "AES-256" : "Encrypted") }
        return parts.joined(separator: " · ")
    }

    var rows: [ArchiveTree.Node] {
        guard let t = tree else { return [] }
        if !searchText.trimmingCharacters(in: .whitespaces).isEmpty { return t.search(searchText) }
        return t.children(of: currentFolder)
    }

    var breadcrumb: [String] { ArchiveTree.breadcrumb(currentFolder) }

    // MARK: Opening

    func showOpenPanel(at directory: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        panel.message = "Choose an archive to open"
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url { openArchive(url) }
    }

    /// Files dropped on the window or Dock icon: archives open, anything else starts Create Archive.
    func handleDropped(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let first = urls.first(where: { FormatTable.isArchive($0) }), urls.count == 1 || urls.allSatisfy({ FormatTable.isArchive($0) }) {
            openArchive(first)
        } else {
            beginCreate(items: urls)
        }
    }

    /// Entry point for `application(_:open:)`: file URLs and i7zip:// Quick Action URLs.
    func handleOpen(_ urls: [URL]) {
        var files: [URL] = []
        for url in urls {
            if url.scheme == "i7zip" { handleQuickAction(url) } else if url.isFileURL { files.append(url) }
        }
        if !files.isEmpty { handleDropped(files) }
    }

    func openArchive(_ url: URL) {
        guard ensureReady() else { return }
        Task { await performOpen(url, password: nil, extractNextTo: false) }
    }

    private func performOpen(_ url: URL, password: String?, extractNextTo: Bool) async {
        guard let service = service else { return }
        let job = SevenZipJob()
        currentJob = job
        let showsProgress = FormatTable.looksLikeCompressedTar(url)
        if showsProgress {
            beginProgress(ProgressState(title: "Opening “\(url.lastPathComponent)”", status: "Decompressing…", totalBytes: Self.fileSize(url)))
        }
        var pw = password
        do {
            var opened: OpenedArchive
            do {
                opened = try await service.open(url, password: pw, job: job, onProgress: progressHandler())
            } catch SevenZipError.passwordRequired {
                // Try a password saved in the Keychain before asking.
                guard pw == nil, let saved = Keychain.password(for: url) else { throw SevenZipError.passwordRequired }
                pw = saved
                opened = try await service.open(url, password: saved, job: job, onProgress: progressHandler())
            }
            finishJob()
            if let pw = pw, password != nil, rememberPassword { Keychain.save(pw, for: url) }
            setArchive(opened, password: pw)
            dismissPasswordPrompt()
            if extractNextTo {
                await performExtract(selection: nil, destination: url.deletingLastPathComponent(), password: archivePassword, quick: true)
            }
        } catch SevenZipError.passwordRequired {
            finishJob()
            askPassword(name: url.lastPathComponent, aes: true, pending: .open(url, extractNextTo: extractNextTo))
        } catch SevenZipError.wrongPassword {
            finishJob()
            if password != nil {
                wrongPassword(pending: .open(url, extractNextTo: extractNextTo))
            } else {
                // A saved Keychain password no longer works: ask.
                askPassword(name: url.lastPathComponent, aes: true, pending: .open(url, extractNextTo: extractNextTo))
            }
        } catch SevenZipError.cancelled {
            finishJob()
            runNextQuickExtract()
        } catch {
            finishJob()
            dismissPasswordPrompt()
            Alerts.error("Couldn’t open “\(url.lastPathComponent)”", error)
            runNextQuickExtract()
        }
    }

    private func setArchive(_ opened: OpenedArchive, password: String?) {
        archive?.close()
        archive = opened
        tree = ArchiveTree(entries: opened.listing.entries)
        archivePassword = password
        currentFolder = ""
        selection = []
        searchText = ""
        addRecent(opened.displayURL)
    }

    func closeArchive() {
        archive?.close()
        archive = nil
        tree = nil
        archivePassword = nil
        currentFolder = ""
        selection = []
    }

    // MARK: Navigation

    func navigate(to folder: String) {
        currentFolder = folder
        selection = []
        searchText = ""
    }

    /// Double-click: enter folders; open files with their default app (extracted to a temp folder).
    func activate(_ ids: Set<String>) {
        guard ids.count == 1, let id = ids.first, let node = tree?.node(id) else { return }
        if node.isDirectory { navigate(to: id); return }
        guard let service = service, let archive = archive else { return }
        let pw = archivePassword
        Task {
            do {
                let url = try await service.extractForDrag(archive, password: pw, archivePath: node.archivePath,
                                                           untaggedVolume: { dest in await Alerts.confirmUntagged(destination: dest) })
                NSWorkspace.shared.open(url)
            } catch SevenZipError.passwordRequired {
                Alerts.info("Password needed", "Extract this archive once with its password, then try again.")
            } catch {
                Alerts.error("Couldn’t open “\(node.name)”", error)
            }
        }
    }

    /// Drag-out: a lazily extracted file promise for Finder.
    func dragProvider(for node: ArchiveTree.Node) -> NSItemProvider? {
        guard let service = service, let archive = archive else { return nil }
        if archive.needsPassword && archivePassword == nil && node.isEncrypted { return nil }
        let provider = NSItemProvider()
        provider.suggestedName = node.name
        let type: UTType = node.isDirectory ? .folder : (UTType(filenameExtension: (node.name as NSString).pathExtension) ?? .data)
        let pw = archivePassword
        let path = node.archivePath
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            let p = Progress(totalUnitCount: 1)
            Task.detached {
                do {
                    let url = try await service.extractForDrag(archive, password: pw, archivePath: path)
                    completion(url, false, nil)
                } catch {
                    completion(nil, false, error)
                }
                p.completedUnitCount = 1
            }
            return p
        }
        return provider
    }

    // MARK: Extract

    func extractWithPanel() {
        guard ensureReady(), let archive = archive else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = archive.displayURL.deletingLastPathComponent()
        panel.prompt = "Extract"
        panel.message = selection.isEmpty ? "Extract all of “\(archive.displayName)” to:" : "Extract \(selection.count) selected item\(selection.count == 1 ? "" : "s") to:"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let sel: [String]? = selection.isEmpty ? nil : selection.compactMap { tree?.node($0)?.archivePath }
        Task { await performExtract(selection: sel, destination: dest, password: archivePassword, quick: false) }
    }

    private func performExtract(selection sel: [String]?, destination: URL, password: String?, quick: Bool) async {
        guard let service = service, let archive = archive else { return }
        let job = SevenZipJob()
        currentJob = job
        let total: UInt64
        if let sel = sel, let t = tree {
            total = sel.reduce(0) { acc, p in acc + (t.node(PathSafety.components(of: p).joined(separator: "/"))?.size ?? 0) }
        } else {
            total = archive.listing.totalSize
        }
        beginProgress(ProgressState(title: "Extracting “\(archive.displayName)”", status: "Extracting…", totalBytes: total))
        do {
            let result = try await service.extract(archive, password: password, selection: sel, destination: destination,
                                                   conflict: { info in await Alerts.askConflict(info) },
                                                   untaggedVolume: { dest in await Alerts.confirmUntagged(destination: dest) },
                                                   job: job, onProgress: progressHandler())
            finishJob()
            if let pw = password { rememberWorkingPassword(pw, for: archive.displayURL) }
            dismissPasswordPrompt()
            if !result.warnings.isEmpty {
                Alerts.info("Extracted with warnings", result.warnings.prefix(10).joined(separator: "\n"))
            }
            if quick, !result.extracted.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(result.extracted)
            }
            if quick { runNextQuickExtract() }
        } catch SevenZipError.passwordRequired {
            finishJob()
            askPassword(name: archive.displayName, aes: archive.listing.isAES256, pending: .extract(selection: sel, destination: destination, quick: quick))
        } catch SevenZipError.wrongPassword {
            finishJob()
            wrongPassword(pending: .extract(selection: sel, destination: destination, quick: quick))
        } catch SevenZipError.cancelled {
            finishJob()
            if quick { runNextQuickExtract() }
        } catch {
            finishJob()
            dismissPasswordPrompt()
            Alerts.error("Couldn’t extract “\(archive.displayName)”", error)
            if quick { runNextQuickExtract() }
        }
    }

    // MARK: Test

    func testArchive() {
        guard ensureReady(), archive != nil else { return }
        Task { await performTest(password: archivePassword) }
    }

    private func performTest(password: String?) async {
        guard let service = service, let archive = archive else { return }
        let job = SevenZipJob()
        currentJob = job
        beginProgress(ProgressState(title: "Testing “\(archive.displayName)”", status: "Testing…", totalBytes: archive.listing.totalSize))
        do {
            let r = try await service.test(archive, password: password, job: job, onProgress: progressHandler())
            finishJob()
            if let pw = password { rememberWorkingPassword(pw, for: archive.displayURL) }
            dismissPasswordPrompt()
            if r.passed {
                Alerts.info("Test complete", "\(r.message.hasSuffix(".") ? String(r.message.dropLast()) : r.message) in “\(archive.displayName)”.")
            } else {
                Alerts.warning("“\(archive.displayName)” has errors", r.message)
            }
        } catch SevenZipError.passwordRequired {
            finishJob()
            askPassword(name: archive.displayName, aes: archive.listing.isAES256, pending: .test)
        } catch SevenZipError.wrongPassword {
            finishJob()
            wrongPassword(pending: .test)
        } catch SevenZipError.cancelled {
            finishJob()
        } catch {
            finishJob()
            dismissPasswordPrompt()
            Alerts.error("Couldn’t test “\(archive.displayName)”", error)
        }
    }

    // MARK: Create / Add

    /// Toolbar Add: add to the open archive when possible, otherwise New Archive.
    func addAction() {
        guard ensureReady() else { return }
        if hasArchive && canAddToArchive {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.prompt = "Add"
            panel.message = "Add items to the top level of “\(archive?.displayName ?? "")”"
            guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
            let items = panel.urls
            Task { await performAdd(items, password: archivePassword) }
        } else {
            newArchiveWithPanel()
        }
    }

    func newArchiveWithPanel() {
        guard ensureReady() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        panel.message = "Choose the files and folders to compress"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        beginCreate(items: panel.urls)
    }

    func beginCreate(items: [URL], destination: URL? = nil) {
        guard ensureReady(), let first = items.first else { return }
        var dir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: first.path, isDirectory: &dir)
        let name = CreateOptions.defaultName(forItems: items, isDirectory: dir.boolValue, format: .sevenZ)
        createDraft = CreateDraft(items: items, name: name, itemIsDirectory: dir.boolValue, destination: destination ?? first.deletingLastPathComponent())
        activeSheet = .create
    }

    func chooseCreateDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = createDraft?.destination
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { createDraft?.destination = url }
    }

    func cancelCreate() {
        activeSheet = nil
        createDraft = nil
    }

    func confirmCreate() {
        guard let draft = createDraft, draft.problem == nil else { return }
        createDraft = nil
        Task { await performCreate(draft) }
    }

    private func performCreate(_ draft: CreateDraft) async {
        guard let service = service else { return }
        let job = SevenZipJob()
        currentJob = job
        let options = draft.options
        var state = ProgressState(title: "Compressing “\(options.fileName)”", status: "Copying and compressing…", totalBytes: ArchiveService.totalSize(of: draft.items))
        state.showsRatio = true
        beginProgress(state)
        do {
            let made = try await service.create(items: draft.items, options: options, destinationDirectory: draft.destination,
                                                conflict: { info in await Alerts.askConflict(info, creating: true) },
                                                job: job, onProgress: progressHandler())
            finishJob()
            if !hasArchive, let first = made.first, made.count == 1 {
                await performOpen(first, password: options.password, extractNextTo: false)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting(made)
            }
        } catch SevenZipError.cancelled {
            finishJob()
        } catch {
            finishJob()
            Alerts.error("Couldn’t create “\(options.fileName)”", error)
        }
    }

    private func performAdd(_ items: [URL], password: String?) async {
        guard let service = service, let archive = archive else { return }
        let job = SevenZipJob()
        currentJob = job
        beginProgress(ProgressState(title: "Adding to “\(archive.displayName)”", status: "Copying and compressing…", totalBytes: ArchiveService.totalSize(of: items)))
        do {
            try await service.add(items: items, to: archive, password: password, job: job, onProgress: progressHandler())
            finishJob()
            await performOpen(archive.displayURL, password: password, extractNextTo: false)
        } catch SevenZipError.passwordRequired {
            finishJob()
            askPassword(name: archive.displayName, aes: archive.listing.isAES256, pending: .add(items))
        } catch SevenZipError.wrongPassword {
            finishJob()
            wrongPassword(pending: .add(items))
        } catch SevenZipError.cancelled {
            finishJob()
        } catch {
            finishJob()
            Alerts.error("Couldn’t add to “\(archive.displayName)”", error)
        }
    }

    // MARK: Password prompt

    private func askPassword(name: String, aes: Bool, pending: PendingAction) {
        self.pending = pending
        passwordPrompt = PasswordPrompt(archiveName: name, isAES: aes)
        activeSheet = .password
    }

    private func wrongPassword(pending: PendingAction) {
        self.pending = pending
        var p = passwordPrompt ?? PasswordPrompt(archiveName: archive?.displayName ?? "", isAES: true)
        p.showError = true
        p.attempts += 1
        passwordPrompt = p
        activeSheet = .password
    }

    func submitPassword(_ password: String, remember: Bool) {
        guard let pending = pending, !password.isEmpty else { return }
        rememberPassword = remember
        self.pending = nil
        switch pending {
        case .open(let url, let next):
            Task { await performOpen(url, password: password, extractNextTo: next) }
        case .extract(let sel, let dest, let quick):
            Task { await performExtract(selection: sel, destination: dest, password: password, quick: quick) }
        case .test:
            Task { await performTest(password: password) }
        case .add(let items):
            Task { await performAdd(items, password: password) }
        }
    }

    func cancelPassword() {
        let wasQuick: Bool
        if case .extract(_, _, let q)? = pending { wasQuick = q } else if case .open(_, let q)? = pending { wasQuick = q } else { wasQuick = false }
        pending = nil
        dismissPasswordPrompt()
        if wasQuick { runNextQuickExtract() }
    }

    private func dismissPasswordPrompt() {
        passwordPrompt = nil
        if activeSheet == .password { activeSheet = nil }
    }

    private func rememberWorkingPassword(_ pw: String, for url: URL) {
        archivePassword = pw
        if rememberPassword { Keychain.save(pw, for: url) }
        rememberPassword = false
    }

    // MARK: Progress

    private func beginProgress(_ state: ProgressState) {
        progress = state
        activeSheet = .progress
    }

    private func progressHandler() -> ProgressHandler {
        return { [weak self] update in
            Task { @MainActor in
                guard let self = self, var p = self.progress else { return }
                p.percent = update.percent
                if let f = update.currentFile { p.currentFile = f }
                if let o = update.outputBytes { p.outputBytes = o }
                self.progress = p
            }
        }
    }

    private func finishJob() {
        currentJob = nil
        progress = nil
        if activeSheet == .progress { activeSheet = nil }
    }

    func cancelCurrentJob() { currentJob?.cancel() }

    func togglePause() {
        guard let job = currentJob, var p = progress else { return }
        if job.isPaused {
            job.resume()
            if let since = p.pausedSince { p.pausedTotal += Date().timeIntervalSince(since) }
            p.pausedSince = nil
            p.paused = false
        } else {
            job.pause()
            p.pausedSince = Date()
            p.paused = true
        }
        progress = p
    }

    // MARK: Quick Actions (i7zip://compress?list=…, i7zip://extract?list=…)

    private func handleQuickAction(_ url: URL) {
        guard let items = QuickActions.readList(from: url), !items.isEmpty else { return }
        switch url.host {
        case "compress":
            beginCreate(items: items)
        case "extract":
            quickExtractQueue.append(contentsOf: items.filter { FormatTable.isArchive($0) })
            if !isBusy && activeSheet == nil { runNextQuickExtract() }
        default:
            break
        }
    }

    private func runNextQuickExtract() {
        guard !quickExtractQueue.isEmpty, !isBusy else { return }
        let next = quickExtractQueue.removeFirst()
        Task { await performOpen(next, password: nil, extractNextTo: true) }
    }

    // MARK: Info, recents, helpers

    func showInfo() { if hasArchive { activeSheet = .info } }

    private func addRecent(_ url: URL) {
        var list = recents.filter { $0.standardizedFileURL != url.standardizedFileURL }
        list.insert(url, at: 0)
        recents = Array(list.prefix(8))
        UserDefaults.standard.set(recents.map { $0.path }, forKey: "recents")
    }

    /// Used by the UI self-test so its temp archives don't linger in Recents.
    func forgetRecents(under dir: URL) {
        recents = recents.filter { !$0.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path) }
        UserDefaults.standard.set(recents.map { $0.path }, forKey: "recents")
    }

    private func ensureReady() -> Bool {
        if service == nil {
            Alerts.warning("7-Zip is missing", "The bundled 7zz executable wasn't found inside i7zip.app. Reinstall the app.")
            return false
        }
        if isBusy || activeSheet == .progress {
            NSSound.beep()
            return false
        }
        return true
    }

    static func fileSize(_ url: URL) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.uint64Value ?? 0
    }

    func cleanup() { archive?.close() }
}
