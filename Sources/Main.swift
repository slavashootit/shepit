import AppKit
import SwiftUI

// MARK: - Menu bar glyph (the microphone of the app icon, in an 18-point box)

enum MenuBarGlyph {
    enum State { case idle, recording, transcribing }

    private static let onDarkBar = NSColor(srgbRed: 1.0, green: 0.604, blue: 0.302, alpha: 1)     // #FF9A4D
    private static let onLightBar = NSColor(srgbRed: 0.949, green: 0.416, blue: 0.106, alpha: 1)   // #F26A1B

    /// Brand orange in every state, deeper on a light menu bar. Recording adds a red dot, and the
    /// capsule fills with the voice so a silent microphone is visible.
    static func image(state: State, level: CGFloat = 0, offline: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            // A layer of its own, so the strike-through cuts the glyph and not the menu bar.
            NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let color = dark ? onDarkBar : onLightBar
            color.set()
            if state == .transcribing {
                for x in [4.0, 9.0, 14.0] {
                    NSBezierPath(ovalIn: NSRect(x: x - 1.5, y: 7.5, width: 3, height: 3)).fill()
                }
                NSGraphicsContext.current?.cgContext.endTransparencyLayer()
                return true
            }
            let capsule = NSRect(x: 6.6, y: 1.8, width: 4.8, height: 8.6)
            let body = NSBezierPath(roundedRect: capsule, xRadius: 2.4, yRadius: 2.4)
            if state == .recording {
                color.withAlphaComponent(0.4).setFill()
                body.fill()
                NSGraphicsContext.saveGraphicsState()
                body.addClip()
                let fill = capsule.height * (0.35 + 0.65 * min(1, level * 1.6))
                color.setFill()
                NSRect(x: capsule.minX, y: capsule.maxY - fill, width: capsule.width, height: fill).fill()
                NSGraphicsContext.restoreGraphicsState()
                color.set()
            } else {
                body.fill()
            }
            let stand = NSBezierPath()
            stand.move(to: NSPoint(x: 4, y: 8.6))
            stand.appendArc(withCenter: NSPoint(x: 9, y: 8.6), radius: 5, startAngle: 180, endAngle: 0, clockwise: true)
            stand.move(to: NSPoint(x: 9, y: 13.6))
            stand.line(to: NSPoint(x: 9, y: 16.2))
            stand.move(to: NSPoint(x: 6.4, y: 16.2))
            stand.line(to: NSPoint(x: 11.6, y: 16.2))
            stand.lineWidth = 1.6
            stand.lineCapStyle = .round
            stand.stroke()
            if offline && state == .idle {
                // Strike-through: no network, local model only
                let cut = NSBezierPath()
                cut.move(to: NSPoint(x: rect.minX + 2.5, y: rect.maxY - 2.5))
                cut.line(to: NSPoint(x: rect.maxX - 2.5, y: rect.minY + 2.5))
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                cut.lineWidth = 3.6
                cut.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                cut.lineWidth = 1.5
                cut.lineCapStyle = .round
                cut.stroke()
            }
            if state == .recording {
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: NSRect(x: 12.6, y: 0, width: 5.4, height: 5.4)).fill()
            }
            NSGraphicsContext.current?.cgContext.endTransparencyLayer()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Шепіт"
        return image
    }

    /// Developer tool: every state on a dark and a light strip, enlarged, for review.
    static func writeSheet(to path: String) {
        let states = [image(state: .idle), image(state: .recording, level: 0), image(state: .recording, level: 0.7),
                      image(state: .transcribing), image(state: .idle, offline: true)]
        let sheet = NSImage(size: NSSize(width: 500, height: 200), flipped: false) { _ in
            let rows: [(NSColor, NSAppearance.Name)] = [(NSColor(white: 0.17, alpha: 1), .darkAqua),
                                                        (NSColor(white: 0.92, alpha: 1), .aqua)]
            for (row, (back, name)) in rows.enumerated() {
                back.setFill()
                NSRect(x: 0, y: row * 100, width: 500, height: 100).fill()
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    for (i, glyph) in states.enumerated() {
                        glyph.draw(in: NSRect(x: i * 100 + 14, y: row * 100 + 14, width: 72, height: 72))
                    }
                }
            }
            return true
        }
        guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

// MARK: - Application Delegate & Menu Bar Controller

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = AppState.shared
        setupMainMenu()
        setupStatusBarItem()

        app.onMenuStateChanged = { [weak self] in
            self?.updateStatusButtonIcon()
        }
        app.onVoiceLevelChanged = { [weak self] level in
            self?.updateStatusGlyphLevel(level)
        }
        app.onOpenMainWindowRequested = { [weak self] section in
            if let section {
                app.selectedSection = section
            }
            self?.showMainWindow()
        }

        app.updater.beforeRelaunch = {
            app.hotkeyManager.stop()
            app.engine.shutdown()
        }
        app.updater.start()

        startedQuietly = Self.launchedWithMac()
        if startedQuietly {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showMainWindow()
        }
    }

    private var startedQuietly = false
    private let launchedAt = Date()

    /// Started by macOS at login (login item, autostart script or reopened windows), not by a person.
    /// Then only the menu bar icon appears.
    private static func launchedWithMac() -> Bool {
        if CommandLine.arguments.contains("--background") { return true }
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            return true
        }
        // The other ways leave no mark, but they all happen in the first minutes after the start of the Mac
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return false }
        return Date().timeIntervalSince1970 - Double(boot.tv_sec) < 240
    }


    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // At login macOS may "open" the app a second time; that is not a request to see the window
        if startedQuietly, Date().timeIntervalSince(launchedAt) < 60 { return false }
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running quietly in Menu Bar so Right Option hotkey always works instantaneously!
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.hotkeyManager.stop()
        AppState.shared.engine.shutdown()
    }

    // MARK: - Main Dashboard Window

    func showMainWindow() {
        if mainWindow == nil {
            let rootView = MainDashboardView(app: AppState.shared)
            let hosting = NSHostingController(rootView: rootView)
            let win = NSWindow(contentViewController: hosting)
            win.title = "Шепіт"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.setContentSize(NSSize(width: 960, height: 650))
            win.center()
            win.isReleasedWhenClosed = false
            win.delegate = self
            mainWindow = win
        }
        AppState.shared.reloadStats()
        AppState.shared.reloadHistory()
        // Dock icon only while the window is open
        NSApp.setActivationPolicy(.regular)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        // Red cross: hide from Dock, keep running in the menu bar
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: - Menu Bar Status Item

    /// A short native menu: record, mode, microphone, and the way into the app.
    /// The system menu always fits the screen, so nothing gets cut off.
    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusButtonIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        let app = AppState.shared
        app.refreshDevices()
        menu.removeAllItems()
        menu.addItem(.sectionHeader(title: "Шепіт · диктування"))

        let recordTitle: String
        switch app.sessionPhase {
        case .idle: recordTitle = "Почати запис"
        case .recording: recordTitle = "Зупинити запис"
        case .transcribing: recordTitle = "Розпізнавання…"
        }
        let record = NSMenuItem(title: recordTitle, action: #selector(menuToggleRecording), keyEquivalent: "")
        record.target = self
        if case .transcribing = app.sessionPhase { record.action = nil }
        menu.addItem(record)
        menu.addItem(.separator())

        let modes = NSMenu()
        for mode in app.settings.modes {
            let item = NSMenuItem(title: mode.name, action: #selector(menuSelectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.id
            item.state = mode.id == app.settings.activeModeID ? .on : .off
            modes.addItem(item)
        }
        let modeItem = NSMenuItem(title: "Режим: \(app.settings.activeMode.name)", action: nil, keyEquivalent: "")
        modeItem.submenu = modes
        menu.addItem(modeItem)

        let mics = NSMenu()
        let system = NSMenuItem(title: "Системний типовий", action: #selector(menuSelectMic(_:)), keyEquivalent: "")
        system.target = self
        system.representedObject = ""
        system.state = app.settings.selectedMicUID.isEmpty ? .on : .off
        mics.addItem(system)
        for dev in app.inputDevices {
            let item = NSMenuItem(title: dev.name, action: #selector(menuSelectMic(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = dev.uid
            item.state = app.settings.selectedMicUID == dev.uid ? .on : .off
            mics.addItem(item)
        }
        let micItem = NSMenuItem(title: "Мікрофон: \(app.currentMicrophoneDisplayName)", action: nil, keyEquivalent: "")
        micItem.submenu = mics
        menu.addItem(micItem)
        menu.addItem(.separator())

        let history = NSMenuItem(title: "Історія", action: #selector(menuOpenHistory), keyEquivalent: "")
        history.target = self
        menu.addItem(history)
        let settings = NSMenuItem(title: "Налаштування", action: #selector(menuOpenSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Вийти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    }

    @objc private func menuSelectMode(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        AppState.shared.settings.activeModeID = id
    }

    @objc private func menuSelectMic(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        AppState.shared.settings.selectedMicUID = uid
    }

    private var lastGlyphLevel: CGFloat = -1

    private func updateStatusButtonIcon() {
        guard let btn = statusItem?.button else { return }
        let app = AppState.shared
        switch app.sessionPhase {
        case .idle:
            lastGlyphLevel = -1
            btn.image = MenuBarGlyph.image(state: .idle, offline: !app.isOnline)
        case .recording:
            btn.image = MenuBarGlyph.image(state: .recording, level: max(0, lastGlyphLevel))
        case .transcribing:
            lastGlyphLevel = -1
            btn.image = MenuBarGlyph.image(state: .transcribing)
        }
    }

    /// Live voice level for the menu bar glyph; redraws only on a visible change.
    private func updateStatusGlyphLevel(_ level: CGFloat) {
        guard case .recording = AppState.shared.sessionPhase else { return }
        let stepped = (level * 12).rounded() / 12
        guard stepped != lastGlyphLevel else { return }
        lastGlyphLevel = stepped
        statusItem?.button?.image = MenuBarGlyph.image(state: .recording, level: stepped)
    }


    // MARK: - Standard macOS App Menu (Enables Cmd+C/V/X/A in TextFields + Cmd+, / Cmd+W / Cmd+Q)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let toggleRec = NSMenuItem(title: "Почати / Зупинити запис", action: #selector(menuToggleRecording), keyEquivalent: "")
        toggleRec.target = self
        appMenu.addItem(toggleRec)

        let transFile = NSMenuItem(title: "Розпізнати файл…", action: #selector(menuTranscribeFile), keyEquivalent: "o")
        transFile.target = self
        appMenu.addItem(transFile)

        let hist = NSMenuItem(title: "Історія…", action: #selector(menuOpenHistory), keyEquivalent: "y")
        hist.target = self
        appMenu.addItem(hist)

        let prefs = NSMenuItem(title: "Налаштування…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)

        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Сховати Шепіт", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Сховати інші", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Показати всі", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Вийти з Шепіт", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (essential for Cmd+C / Cmd+V / Cmd+A inside SwiftUI TextFields!)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Редагування")
        editMenu.addItem(withTitle: "Скасувати", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Повторити", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Вирізати", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Скопіювати", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Вставити", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Вибрати все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu
        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: "Вікно")
        let openDash = NSMenuItem(title: "Головне вікно", action: #selector(menuOpenHome), keyEquivalent: "1")
        openDash.target = self
        winMenu.addItem(openDash)
        winMenu.addItem(withTitle: "Згорнути", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Закрити вікно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu Actions


    @objc private func menuToggleRecording() {
        AppState.shared.toggleRecordingFromMenuOrButton()
    }

    @objc private func menuTranscribeFile() {
        AppState.shared.promptAndTranscribeFile()
    }

    @objc private func menuOpenHistory() {
        AppState.shared.selectedSection = .history
        showMainWindow()
    }

    @objc private func menuOpenSettings() {
        AppState.shared.selectedSection = .configuration
        showMainWindow()
    }

    @objc private func menuOpenHome() {
        AppState.shared.selectedSection = .home
        showMainWindow()
    }

}

// MARK: - Entry Point

@main
@MainActor
struct ShepitMain {
    private static var retainedDelegate: AppDelegate?

    static func main() {
        let args = CommandLine.arguments
        if args.count >= 3 && args[1] == "--glyphs" {
            MenuBarGlyph.writeSheet(to: args[2])
            exit(0)
        }

        if args.count >= 4 && args[1] == "--snapshot" {
            // Developer tool: off-screen PNGs of every screen ("window") or every pill state ("hud")
            AppState.snapshotMode = true
            let snapApp = NSApplication.shared
            snapApp.setActivationPolicy(.prohibited)
            if args[2] == "hud" {
                SnapshotTool.runHUD(outDir: args[3])
            } else {
                SnapshotTool.runMainWindow(outDir: args[3])
            }
            exit(0)
        }

        let app = NSApplication.shared
        // The Dock icon comes with the window (showMainWindow), so a quiet start does not flash it
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.run()
    }
}
