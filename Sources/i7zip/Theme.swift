import AppKit
import SwiftUI

/// Design tokens from design/v01/spec.md §2 (light / dark).
enum Theme {
    static func dynamic(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil ? dark : light
        })
    }
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }

    static let muted = dynamic(hex(0x6E6E73), hex(0x98989D))
    static let line = dynamic(NSColor(white: 0, alpha: 0.10), NSColor(white: 1, alpha: 0.10))
    static let lineStrong = dynamic(NSColor(white: 0, alpha: 0.16), NSColor(white: 1, alpha: 0.16))
    static let danger = Color(nsColor: hex(0xFF3B30))
    static let badgeLockBG = dynamic(hex(0xFF9500, 0.16), hex(0xFF9F0A, 0.22))
    static let badgeLockFG = dynamic(hex(0xC93400), hex(0xFFD60A))
    static let badgeBG = dynamic(NSColor(white: 0, alpha: 0.07), NSColor(white: 1, alpha: 0.12))
    static let content = dynamic(hex(0xFFFFFF), hex(0x1C1C1E))
    static let chrome = dynamic(hex(0xF5F5F7), hex(0x1E1E1E))
}

/// Status-bar badge ("7z", "AES-256").
struct Badge: View {
    var text: String
    var systemImage: String? = nil
    var lock = false
    var body: some View {
        HStack(spacing: 3) {
            if let s = systemImage { Image(systemName: s).font(.system(size: 8, weight: .bold)) }
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(lock ? Theme.badgeLockFG : Color.primary.opacity(0.8))
        .background(RoundedRectangle(cornerRadius: 4).fill(lock ? Theme.badgeLockBG : Theme.badgeBG))
    }
}

/// Horizontal shake for the wrong-password state.
struct Shake: GeometryEffect {
    var travel: CGFloat = 8
    var shakes: CGFloat = 3
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: travel * sin(animatableData * .pi * shakes * 2), y: 0))
    }
}

/// Icon-over-label toolbar button, as in the mock.
struct ToolbarActionButton: View {
    var title: String
    var systemImage: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage).font(.system(size: 14, weight: .regular)).frame(height: 16)
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .frame(minWidth: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
    }
}
