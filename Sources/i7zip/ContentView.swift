import AppKit
import SwiftUI
import UniformTypeIdentifiers
import I7zipCore

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            DetailView()
        }
        .navigationTitle(model.windowTitle)
        .frame(minWidth: 760, minHeight: 480)
        .sheet(item: $model.activeSheet) { sheet in
            Group {
                switch sheet {
                case .create: CreateArchiveSheet()
                case .progress: ProgressSheet()
                case .password: PasswordSheet()
                case .info: InfoSheet()
                }
            }
            .environmentObject(model)
        }
    }
}

// MARK: Sidebar

struct SidebarView: View {
    @EnvironmentObject var model: AppModel

    struct Favorite: Identifiable {
        var title: String
        var symbol: String
        var url: URL
        var id: String { url.path }
    }

    private var favorites: [Favorite] {
        let fm = FileManager.default
        func dir(_ d: FileManager.SearchPathDirectory) -> URL { fm.urls(for: d, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser }
        let fullName = NSFullUserName().isEmpty ? "Home" : NSFullUserName()
        return [Favorite(title: "Documents", symbol: "folder.fill", url: dir(.documentDirectory)),
                Favorite(title: "Desktop", symbol: "desktopcomputer", url: dir(.desktopDirectory)),
                Favorite(title: "Downloads", symbol: "arrow.down.circle", url: dir(.downloadsDirectory)),
                Favorite(title: fullName, symbol: "house.fill", url: fm.homeDirectoryForCurrentUser)]
    }

    var body: some View {
        List {
            Section("Recents") {
                if model.recents.isEmpty {
                    Text("No recent archives").foregroundStyle(.secondary).font(.system(size: 12))
                }
                ForEach(model.recents, id: \.self) { url in
                    Button { model.openArchive(url) } label: {
                        Label {
                            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        } icon: {
                            Image(nsImage: FileIcons.archiveGlyph)
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isCurrent(url) ? AnyView(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)).padding(.horizontal, 8)) : nil)
                    .help(url.path)
                }
            }
            Section("Favorites") {
                ForEach(favorites) { fav in
                    Button { model.showOpenPanel(at: fav.url) } label: {
                        Label { Text(fav.title) } icon: { Image(systemName: fav.symbol).foregroundStyle(Color.accentColor) }
                    }
                    .buttonStyle(.plain)
                    .help("Open an archive in \(fav.title)")
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func isCurrent(_ url: URL) -> Bool {
        model.archive?.displayURL.standardizedFileURL == url.standardizedFileURL
    }
}

// MARK: Detail

struct DetailView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.hasArchive {
                PathBar()
                Divider()
                ArchiveTable()
            } else {
                EmptyDropView()
            }
            Divider()
            StatusBar()
        }
        .background(Theme.content)
        .onDrop(of: [.fileURL], isTargeted: $model.dropTargeted) { providers in
            loadURLs(providers) { urls in model.handleDropped(urls) }
            return true
        }
        .modifier(WindowTitleStyle())
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                ToolbarActionButton(title: "Extract", systemImage: "tray.and.arrow.up") { model.extractWithPanel() }
                    .disabled(!model.hasArchive)
                ToolbarActionButton(title: "Add", systemImage: "plus") { model.addAction() }
                ToolbarActionButton(title: "Test", systemImage: "checkmark.seal") { model.testArchive() }
                    .disabled(!model.hasArchive)
                ToolbarActionButton(title: "Info", systemImage: "info.circle") { model.showInfo() }
                    .disabled(!model.hasArchive)
            }
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search")
    }
}

/// Title + subtitle at the leading edge of the toolbar, as in the mock. On
/// macOS 15+ the system title is replaced by a custom block (icon, name,
/// "7-Zip · AES-256"); macOS 14 keeps the system title with a subtitle.
struct WindowTitleStyle: ViewModifier {
    @EnvironmentObject var model: AppModel

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .toolbar(removing: .title)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        HStack(spacing: 8) {
                            if model.hasArchive { Image(nsImage: FileIcons.archiveGlyph).resizable().frame(width: 20, height: 20) }
                            VStack(alignment: .leading, spacing: 0) {
                                Text(model.windowTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(model.windowSubtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(minWidth: 120, alignment: .leading)
                        }
                        .padding(.trailing, 12)
                    }
                }
        } else {
            content.navigationSubtitle(model.windowSubtitle)
        }
    }
}

/// Resolve dropped file URLs (NSItemProvider → URL) on the main actor.
func loadURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
    let group = DispatchGroup()
    final class Collector: @unchecked Sendable { var urls: [URL] = []; let lock = NSLock() }
    let c = Collector()
    for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        group.enter()
        p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let d = item as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
            else if let u = item as? URL { url = u }
            if let u = url { c.lock.lock(); c.urls.append(u); c.lock.unlock() }
            group.leave()
        }
    }
    group.notify(queue: .main) {
        let urls = c.urls
        MainActor.assumeIsolated { completion(urls) }
    }
}

struct PathBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Button { model.navigate(to: "") } label: {
                HStack(spacing: 5) {
                    Image(nsImage: FileIcons.archiveGlyph).resizable().frame(width: 14, height: 14)
                    Text(model.windowTitle).font(.system(size: 12, weight: model.breadcrumb.isEmpty ? .semibold : .medium))
                }
            }
            .buttonStyle(.plain)
            let crumbs = model.breadcrumb
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, name in
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                Button { model.navigate(to: crumbs[0...i].joined(separator: "/")) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill").font(.system(size: 11)).foregroundStyle(Color.accentColor)
                        Text(name).font(.system(size: 12, weight: i == crumbs.count - 1 ? .semibold : .medium))
                    }
                }
                .buttonStyle(.plain)
            }
            if !model.searchText.isEmpty {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                Text("Search results").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
    }
}

extension ArchiveTree.Node {
    var modifiedForSort: Date { modified ?? .distantPast }
}

struct ArchiveTable: View {
    @EnvironmentObject var model: AppModel
    @State private var sortOrder = [KeyPathComparator(\ArchiveTree.Node.name)]

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = false
        return f
    }()

    private var sortedRows: [ArchiveTree.Node] {
        let sorted = model.rows.sorted(using: sortOrder)
        // Folders stay on top, as in Finder.
        return sorted.filter { $0.isDirectory } + sorted.filter { !$0.isDirectory }
    }

    var body: some View {
        Table(of: ArchiveTree.Node.self, selection: $model.selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { node in
                HStack(spacing: 6) {
                    Image(nsImage: FileIcons.icon(for: node))
                    Text(model.searchText.isEmpty ? node.name : node.id).lineLimit(1).truncationMode(.middle)
                    if node.isSymlink { Image(systemName: "arrow.turn.up.right").font(.system(size: 9)).foregroundStyle(.secondary) }
                }
            }
            .width(min: 180, ideal: 420)
            TableColumn("Size", value: \.size) { node in
                Text(Formatting.bytes(node.size)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 88)
            TableColumn("Packed", value: \.packedSize) { node in
                Text(node.packedSize == 0 && node.size > 0 ? "—" : Formatting.bytes(node.packedSize)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 88)
            TableColumn("Modified", value: \.modifiedForSort) { node in
                Text(node.modified.map { Self.dateFormatter.string(from: $0) } ?? "—").monospacedDigit()
            }
            .width(min: 120, ideal: 180)
        } rows: {
            ForEach(sortedRows) { node in
                TableRow(node)
                    .itemProvider { model.dragProvider(for: node) }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty {
                Button("Open") { model.activate(ids) }.disabled(ids.count != 1)
                Button("Extract…") { model.selection = ids; model.extractWithPanel() }
            }
        } primaryAction: { ids in
            model.activate(ids)
        }
    }
}

struct StatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if let a = model.archive {
                let rows = model.rows
                Text("\(rows.count) item\(rows.count == 1 ? "" : "s")")
                dot
                Text(Formatting.bytes(a.listing.totalSize))
                dot
                Text("Packed \(Formatting.bytes(a.listing.totalPacked))")
                dot
                Text("Ratio \(Formatting.ratio(packed: a.listing.totalPacked, size: a.listing.totalSize))")
                Spacer()
                Badge(text: FormatTable.badge(forType: a.outerType.map { "tar.\(FormatTable.badge(forType: $0))" } ?? a.listing.info.type))
                if a.needsPassword {
                    Badge(text: a.listing.isAES256 ? "AES-256" : "Encrypted", systemImage: "lock.fill", lock: true)
                }
            } else {
                Text("No archive open")
                Spacer()
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Theme.chrome.opacity(0.6))
    }

    private var dot: some View { Text("·").foregroundStyle(.tertiary) }
}

struct EmptyDropView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let hover = model.dropTargeted
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 34, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .padding(.bottom, 6)
                Text(hover ? "Drop to open" : "Drop an archive to open, or files to compress")
                    .font(.system(size: 20, weight: .semibold))
                    .tracking(-0.4)
                Text("Open a 7z, zip, tar, gz, or xz archive — or drop files to\ncreate a new one. Powered by 7-Zip.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("Open…") { model.showOpenPanel() }
                    Button("New Archive…") { model.newArchiveWithPanel() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .controlSize(.regular)
                .padding(.top, 10)
                .opacity(hover ? 0 : 1)
            }
            .padding(.vertical, 40)
            .frame(width: 520)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(hover ? Color.accentColor.opacity(0.08) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(hover ? Color.accentColor : Theme.lineStrong,
                                  style: StrokeStyle(lineWidth: hover ? 2 : 1.5, dash: hover ? [] : [5, 4]))
            )
            .animation(.easeOut(duration: 0.15), value: hover)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
