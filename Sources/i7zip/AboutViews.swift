import AppKit
import SwiftUI

// MARK: About (spec §6.6) — 400 × 560

struct AboutView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 128, height: 128)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
                .padding(.top, 28)
            Text("i7zip").font(.system(size: 20, weight: .semibold)).tracking(-0.6).padding(.top, 14)
            Text("Version \(AppInfo.displayVersion)").font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 2)
            VStack(spacing: 3) {
                Text("Powered by 7-Zip").font(.system(size: 13, weight: .semibold))
                Text("7-Zip by Igor Pavlov ([7-zip.org](https://www.7-zip.org)) is used under the GNU LGPL.")
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 20)
            .padding(.horizontal, 36)
            Text(AppInfo.author).font(.system(size: 13, weight: .semibold)).padding(.top, 20)
            Button("Licenses / Acknowledgements") { openWindow(id: "licenses") }
                .controlSize(.large)
                .padding(.top, 20)
            Spacer(minLength: 12)
            Text(AppInfo.copyright).font(.system(size: 11)).foregroundStyle(Theme.muted).padding(.bottom, 18)
        }
        .frame(width: 400, height: 560)
        .background(Theme.content)
    }
}

// MARK: Licenses / Acknowledgements — 560 × 620

struct LicensesView: View {
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    section("7-Zip", "Igor Pavlov · 7-zip.org · GNU Lesser General Public License (LGPL)")
                    Text("i7zip is an unofficial macOS interface that bundles the official **7zz** command-line tool. It is not affiliated with, endorsed by, or a substitute for the official 7-Zip project or Igor Pavlov.")
                    Text("7-Zip is copyright © 1999–2026 Igor Pavlov and is used under the GNU Lesser General Public License, with the unRAR license restriction for its RAR decoder and BSD licenses for some parts. This build bundles 7zz \(AppInfo.sevenZipVersion), unmodified. The full license texts are below.")
                    HStack(spacing: 14) {
                        Link("7-Zip source code", destination: AppInfo.sevenZipSource)
                        Link("7-Zip on GitHub", destination: AppInfo.sevenZipGitHub)
                        Link("GNU LGPL 2.1", destination: AppInfo.lgpl)
                    }
                    .font(.system(size: 12))

                    section("This application", "i7zip · \(AppInfo.copyright) · MIT License")
                        .padding(.top, 10)
                    Text("A native SwiftUI front end for creating, browsing, testing, and extracting archives through 7zz. The app name and icon are original and are not the 7-Zip name, logo, or wordmark.")

                    section("Third-party notices", "Full text, as shipped in THIRD-PARTY-NOTICES.txt")
                        .padding(.top, 10)
                    Text(AppInfo.thirdPartyNotices)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                }
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismissWindow(id: "licenses") }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .padding(14)
            .background(Theme.chrome)
        }
        .frame(width: 560, height: 620)
        .background(Theme.content)
    }

    private func section(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }
}
