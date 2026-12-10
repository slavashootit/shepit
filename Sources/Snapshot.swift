import AppKit
import SwiftUI

/// Developer tool: `Shepit --snapshot <dir>` renders every screen to PNG off-screen (no window is shown,
/// hotkeys and the recognition worker stay off). Used for before/after design reviews.
@MainActor
enum SnapshotTool {
    static func render<V: View>(_ view: V, size: NSSize, dark: Bool, background: NSColor? = nil, to path: String) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(
            contentRect: NSRect(x: -6000, y: -6000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        win.appearance = appearance
        win.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = size
        // Paint the window colour first: the hosting view itself is transparent
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            var fill = background ?? NSColor.windowBackgroundColor
            appearance?.performAsCurrentDrawingAppearance {
                fill = fill.usingColorSpace(.deviceRGB) ?? fill
            }
            fill.setFill()
            NSRect(origin: .zero, size: size).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        win.contentView = nil
    }

    static func runMainWindow(outDir: String) {
        let app = AppState.shared
        AppState.snapshotSamples = deskSamples()
        app.reloadHistory()
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        for dark in [true, false] {
            for section in AppSection.allCases {
                app.historySearch = section == .history ? "з’явиться" : ""
                app.selectedSection = section
                let name = "\(section.rawValue)_\(dark ? "dark" : "light").png"
                render(MainDashboardView(app: app), size: NSSize(width: 960, height: 650), dark: dark, to: "\(outDir)/\(name)")
            }
            app.historySearch = ""
            app.selectedSection = .home
            app.reloadHistory()
            let menuBg = dark
                ? NSColor(calibratedRed: 0.078, green: 0.071, blue: 0.055, alpha: 1)
                : NSColor(calibratedRed: 0.957, green: 0.937, blue: 0.902, alpha: 1)
            render(StatusMenuView(app: app, updater: app.updater), size: NSSize(width: 300, height: 480), dark: dark, background: menuBg, to: "\(outDir)/menu_\(dark ? "dark" : "light").png")
        }
    }

    /// Invented phrases so the desk can be reviewed without anyone's real history.
    private static func deskSamples() -> [RecordingItem] {
        let cal = Calendar.current
        func at(daysAgo: Int, hour: Int, minute: Int) -> Date {
            let day = cal.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        func item(id: String, when: Date, app: String, mode: String, text: String) -> RecordingItem {
            RecordingItem(
                id: id, timestamp: when, durationMs: 4200, wordCount: text.split(whereSeparator: \.isWhitespace).count,
                charCount: text.count, processingMs: 250, appName: app, appBundleID: "", modeName: mode,
                engineUsed: "Parakeet Ultra", text: text, rawText: text, audioFile: "", noVoice: false,
                fromFile: false, groqAssisted: false
            )
        }
        return [
            item(id: "snap-1", when: at(daysAgo: 0, hour: 14, minute: 2), app: "Cursor", mode: "Чиста думка",
                 text: "Треба замінити акаунт у цьому додатку, бо старий уже не пускає."),
            item(id: "snap-2", when: at(daysAgo: 0, hour: 13, minute: 41), app: "Пошта", mode: "Діловий тон",
                 text: "Добрий день. Лізинг підтвердили, відвантаження плануємо на четвер."),
            item(id: "snap-3", when: at(daysAgo: 0, hour: 11, minute: 18), app: "Нотатки", mode: "Список задач",
                 text: "Купити каву, перевірити мікрофон перед дзвінком і віддати монтаж."),
            item(id: "snap-4", when: at(daysAgo: 1, hour: 18, minute: 6), app: "Cursor", mode: "Чиста думка",
                 text: "Поставте апостроф у слові «з’явиться» і приберіть «ну» на початку.")
        ]
    }
}
