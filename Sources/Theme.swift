import SwiftUI
import AppKit

/// One place for the app's visual constants: a single accent, three radii, one type scale.
enum Theme {
    // Accent — the brand orange. Everything else stays quiet.
    // On light surfaces it deepens, otherwise text in this colour cannot be read.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua
            ? NSColor(srgbRed: 0.706, green: 0.314, blue: 0.051, alpha: 1)   // #B4500D
            : NSColor(srgbRed: 1.0, green: 0.604, blue: 0.302, alpha: 1)     // #FF9A4D
    })
    static let accentLight = Color(.sRGB, red: 1.0, green: 0.816, blue: 0.604)   // #FFD09A
    static let accentDeep = Color(.sRGB, red: 0.949, green: 0.416, blue: 0.106)  // #F26A1B
    static let onAccent = Color(.sRGB, red: 0.169, green: 0.071, blue: 0.0)      // #2B1200
    // Hands-free and warnings must not look like the accent.
    static let handsFree = accentLight
    static let danger = Color(red: 0.98, green: 0.36, blue: 0.34)
    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua
            ? NSColor(srgbRed: 0.478, green: 0.365, blue: 0.0, alpha: 1)     // readable on paper
            : NSColor(srgbRed: 0.95, green: 0.80, blue: 0.30, alpha: 1)
    })
    static let offline = Color(white: 0.62)

    // Radii: small controls, cards, large surfaces
    static let radiusS: CGFloat = 7
    static let radiusM: CGFloat = 12
    static let radiusL: CGFloat = 16

    // Type scale (pt). Two weights only: regular and semibold.
    static let caption: CGFloat = 11
    static let body: CGFloat = 13
    static let title: CGFloat = 15
    static let headline: CGFloat = 20
    static let display: CGFloat = 34

    static func font(_ size: CGFloat, strong: Bool = false) -> Font {
        .system(size: size, weight: strong ? .semibold : .regular)
    }

    static func digits(_ size: CGFloat, strong: Bool = true) -> Font {
        .system(size: size, weight: strong ? .semibold : .regular, design: .rounded).monospacedDigit()
    }

    /// Snapshot tool only: replace live blur with a flat fill (blur cannot be rendered off-screen).
    static var flatSurfaces = false

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Standard state-change spring; collapses to a short fade when the system asks for less motion.
    static var spring: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.34, dampingFraction: 0.78)
    }
}

/// System blur material for floating surfaces.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

/// Floating surface: live blur on screen, flat stand-in for off-screen snapshots.
struct HUDSurface: View {
    var body: some View {
        if Theme.flatSurfaces {
            Color(red: 0.10, green: 0.11, blue: 0.13)
        } else {
            VisualEffectBackground().overlay(Color.black.opacity(0.34))
        }
    }
}
