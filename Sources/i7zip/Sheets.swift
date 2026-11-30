import AppKit
import SwiftUI
import I7zipCore

// MARK: Create Archive (spec §6.3)

struct CreateArchiveSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var showPassword = false

    private var draft: Binding<CreateDraft> {
        Binding(get: { model.createDraft ?? CreateDraft(items: [], name: "", destination: FileManager.default.homeDirectoryForCurrentUser) },
                set: { model.createDraft = $0 })
    }

    var body: some View {
        let d = draft.wrappedValue
        VStack(spacing: 0) {
            VStack(spacing: 3) {
                Text("Create Archive").font(.system(size: 15, weight: .semibold)).tracking(-0.3)
                Text("Compress the selected items — powered by 7-Zip.").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    .help(d.items.map { $0.path }.joined(separator: "\n"))
            }
            .padding(.bottom, 16)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    label("Name")
                    HStack(spacing: 6) {
                        TextField("", text: draft.name).textFieldStyle(.roundedBorder)
                        Text(".\(d.format.fileExtension)").foregroundStyle(Theme.muted).frame(minWidth: 22, alignment: .leading)
                    }
                }
                GridRow {
                    label("Format")
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: draft.format) {
                            ForEach(CreateFormat.allCases) { Text($0.displayName).tag($0) }
                        }
                        .labelsHidden()
                        caption("gzip and xz wrap a single file only.")
                    }
                }
                GridRow {
                    label("Compression")
                    VStack(spacing: 2) {
                        Slider(value: draft.levelIndex, in: 0...5, step: 1)
                            .disabled(!d.format.supportsLevel)
                        HStack {
                            ForEach(CompressionLevel.allCases) { level in
                                Text(level.label)
                                    .font(.system(size: 10, weight: level == d.level ? .semibold : .regular))
                                    .foregroundStyle(level == d.level ? Color.primary : Theme.muted)
                                if level != .ultra { Spacer(minLength: 0) }
                            }
                        }
                    }
                }
                GridRow {
                    label("Password")
                    passwordField(draft.password, placeholder: d.format.supportsPassword ? "Optional" : "Not available for \(d.format.displayName)")
                        .disabled(!d.format.supportsPassword)
                }
                GridRow {
                    label("Verify")
                    Group {
                        if showPassword { TextField("", text: draft.verify) } else { SecureField("", text: draft.verify) }
                    }
                    .textFieldStyle(.roundedBorder)
                    .disabled(!d.format.supportsPassword || d.password.isEmpty)
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Encrypt file names", isOn: Binding(
                            get: { d.encryptNamesEnabled && d.encryptNames },
                            set: { draft.wrappedValue.encryptNames = $0 }))
                            .toggleStyle(.checkbox)
                            .disabled(!d.encryptNamesEnabled)
                        caption("Available for 7z format only. Disabled for zip, tar, gz, and xz.")
                    }
                }
                GridRow {
                    label("Split into volumes")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Picker("", selection: draft.volumeChoice) {
                                ForEach(VolumeChoice.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            if d.volumeChoice == .custom {
                                TextField("MB", text: draft.customMB).textFieldStyle(.roundedBorder).frame(width: 80)
                                Text("MB").foregroundStyle(Theme.muted)
                            }
                        }
                        caption("100 MB, 700 MB, 4 GB (FAT32), or a custom size.")
                    }
                }
                GridRow {
                    label("Destination")
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.accentColor).font(.system(size: 11))
                            Text((d.destination.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.content))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.lineStrong))
                        .help(d.destination.path)
                        Button("Choose…") { model.chooseCreateDestination() }
                    }
                }
            }

            if let problem = d.problem, !(problem == "The passwords don't match." && d.verify.isEmpty) {
                Text(problem).font(.system(size: 11)).foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 110)
                    .padding(.top, 8)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { model.cancelCreate() }.keyboardShortcut(.cancelAction)
                Button("Create") { model.confirmCreate() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(d.problem != nil)
            }
            .padding(.top, 18)
        }
        .padding(20)
        .frame(width: 520)
        .onChange(of: d.format) { oldFormat, newFormat in
            draft.wrappedValue.formatChanged(from: oldFormat, to: newFormat)
            // Encrypt file names defaults on for 7z with a password; other formats can't.
            if newFormat.supportsEncryptedNames { draft.wrappedValue.encryptNames = true }
            if !newFormat.supportsPassword { draft.wrappedValue.password = ""; draft.wrappedValue.verify = "" }
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.system(size: 13)).frame(width: 100, alignment: .trailing).gridColumnAlignment(.trailing)
    }

    private func caption(_ s: String) -> some View {
        Text(s).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
    }

    private func passwordField(_ text: Binding<String>, placeholder: String) -> some View {
        ZStack(alignment: .trailing) {
            Group {
                if showPassword { TextField(placeholder, text: text) } else { SecureField(placeholder, text: text) }
            }
            .textFieldStyle(.roundedBorder)
            Button { showPassword.toggle() } label: {
                Image(systemName: showPassword ? "eye.slash" : "eye").foregroundStyle(Theme.muted)
            }
            .buttonStyle(.borderless)
            .padding(.trailing, 6)
            .help(showPassword ? "Hide password" : "Show password")
        }
    }
}

// MARK: Progress (spec §6.4)

struct ProgressSheet: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            content(now: context.date)
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if let p = model.progress {
            let elapsed = p.elapsed(at: now)
            let stats = ProgressStats.compute(percent: p.percent, totalBytes: p.totalBytes, elapsed: elapsed)
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 3) {
                    Text(p.title).font(.system(size: 15, weight: .semibold)).tracking(-0.3).lineLimit(1).truncationMode(.middle)
                    Text("Powered by 7-Zip").font(.system(size: 11)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 14)
                HStack {
                    Text(p.paused ? "Paused" : p.status).font(.system(size: 13))
                    Spacer()
                    Text("\(p.percent)%").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                }
                ProgressView(value: stats.fraction).progressViewStyle(.linear).padding(.vertical, 6)
                HStack(spacing: 6) {
                    Image(systemName: "doc").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    Text(p.currentFile ?? " ").font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                }
                .padding(.top, 4)
                Group {
                    Text(bytesLine(stats))
                    Text(timeLine(p, stats))
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .monospacedDigit()
                .padding(.top, 3)
                HStack(spacing: 8) {
                    Spacer()
                    Button { model.togglePause() } label: {
                        Label(p.paused ? "Resume" : "Pause", systemImage: p.paused ? "play.fill" : "pause.fill")
                    }
                    Button("Cancel") { model.cancelCurrentJob() }.keyboardShortcut(.cancelAction)
                }
                .padding(.top, 18)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func bytesLine(_ s: ProgressStats) -> String {
        guard s.bytesTotal > 0 else { return " " }
        var line = "\(Formatting.bytes(s.bytesDone)) of \(Formatting.bytes(s.bytesTotal))"
        if s.bytesPerSecond > 0 { line += " · \(Formatting.bytes(UInt64(s.bytesPerSecond)))/s" }
        return line
    }

    private func timeLine(_ p: ProgressState, _ s: ProgressStats) -> String {
        var parts = ["Elapsed \(Formatting.duration(s.elapsed))"]
        if let r = s.remaining { parts.append("Remaining \(Formatting.duration(r))") }
        if p.showsRatio, let out = p.outputBytes, s.bytesDone > 0 {
            parts.append("Ratio \(Formatting.ratio(packed: out, size: s.bytesDone))")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: Password (spec §6.5)

struct PasswordSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var password = ""
    @State private var show = false
    @State private var remember = false
    @FocusState private var focused: Bool

    var body: some View {
        let prompt = model.passwordPrompt ?? PasswordPrompt(archiveName: "", isAES: false)
        VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.06))
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: "lock.fill").font(.system(size: 18)).foregroundStyle(Color.accentColor))
                .padding(.bottom, 12)
            Text("Enter Archive Password").font(.system(size: 15, weight: .semibold)).tracking(-0.3)
            Text(prompt.isAES ? "“\(prompt.archiveName)” is encrypted with AES-256." : "“\(prompt.archiveName)” is encrypted.")
                .font(.system(size: 12)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                .padding(.top, 3)
                .padding(.bottom, 16)
            ZStack(alignment: .trailing) {
                Group {
                    if show { TextField("Password", text: $password) } else { SecureField("Password", text: $password) }
                }
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(submit)
                Button { show.toggle() } label: {
                    Image(systemName: show ? "eye.slash" : "eye").foregroundStyle(Theme.muted)
                }
                .buttonStyle(.borderless)
                .padding(.trailing, 6)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.danger, lineWidth: prompt.showError ? 1.5 : 0)
                    .padding(-1)
            )
            .modifier(Shake(animatableData: CGFloat(prompt.attempts)))
            .animation(.linear(duration: 0.4), value: prompt.attempts)
            if prompt.showError {
                Text("Incorrect password. Try again.")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Show password", isOn: $show).toggleStyle(.checkbox)
                Toggle("Remember in Keychain", isOn: $remember).toggleStyle(.checkbox)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { model.cancelPassword() }.keyboardShortcut(.cancelAction)
                Button("OK", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(password.isEmpty)
            }
            .padding(.top, 18)
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        model.submitPassword(password, remember: remember)
    }
}

// MARK: Info

struct InfoSheet: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let a = model.archive {
                HStack(spacing: 10) {
                    Image(nsImage: FileIcons.archiveGlyph).resizable().frame(width: 32, height: 32)
                    VStack(alignment: .leading) {
                        Text(a.displayName).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text(model.windowSubtitle).font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(rows(a)) { row in
                        GridRow {
                            Text(row.label).foregroundStyle(Theme.muted).gridColumnAlignment(.trailing)
                            Text(row.value).textSelection(.enabled).lineLimit(3)
                        }
                    }
                }
                .font(.system(size: 12))
            }
            HStack {
                Spacer()
                Button("Done") { model.activeSheet = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    struct InfoRow: Identifiable {
        var label: String
        var value: String
        var id: String { label }
    }

    private func rows(_ a: OpenedArchive) -> [InfoRow] {
        let l = a.listing
        var r: [(String, String)] = [
            ("Location", (a.displayURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath),
            ("Format", a.outerType.map { "tar inside \($0)" } ?? l.info.type),
        ]
        if let m = l.info.method, !m.isEmpty { r.append(("Method", m)) }
        if let s = l.info.solid { r.append(("Solid", s ? "Yes" : "No")) }
        if let b = l.info.blocks { r.append(("Blocks", "\(b)")) }
        if let v = l.info.containers.first?["Volumes"] { r.append(("Volumes", v)) }
        r.append(("Files", "\(l.fileCount)"))
        r.append(("Folders", "\(l.entries.filter { $0.isDirectory }.count)"))
        r.append(("Size", Formatting.bytes(l.totalSize)))
        r.append(("Packed", Formatting.bytes(l.totalPacked)))
        r.append(("Ratio", Formatting.ratio(packed: l.totalPacked, size: l.totalSize)))
        r.append(("Encryption", !a.needsPassword ? "None" : (l.isAES256 ? "AES-256" : "Yes") + (a.headersEncrypted ? ", file names encrypted" : "")))
        if let p = l.info.physicalSize { r.append(("Archive size", Formatting.bytes(p))) }
        r.append(("7-Zip", "7zz \(AppInfo.sevenZipVersion)"))
        return r.map { InfoRow(label: $0.0, value: $0.1) }
    }
}
