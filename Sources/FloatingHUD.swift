import Foundation
import AppKit
import SwiftUI

enum HUDTone: Equatable {
    case success
    case neutral
    case warning
    case error

    var color: Color {
        switch self {
        case .success: return Theme.accent
        case .neutral: return Color.white.opacity(0.78)
        case .warning: return Theme.warning
        case .error: return Theme.danger
        }
    }
}

/// Where the recording pill lives. `custom` is wherever it was last dragged to.
enum HUDPosition: String, CaseIterable, Identifiable {
    case bottom, top, left, right, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottom: return "Знизу"
        case .top: return "Зверху"
        case .left: return "Зліва"
        case .right: return "Справа"
        case .custom: return "Своє місце"
        }
    }
}

/// A place on any screen, as fractions of its usable area, so it survives a change of display.
struct HUDSpot: Equatable {
    enum Align: Int { case leading, center, trailing }
    var x: CGFloat
    var y: CGFloat
    /// Which part of the pill `x` points at: its left edge, middle or right edge
    var align: Align = .center
    /// The pill sits in the upper half: `y` is its top edge and messages open underneath
    var below: Bool = false

    private static let side: CGFloat = 16
    private static let topPad: CGFloat = 14
    private static let bottomPad: CGFloat = 22

    static func preset(_ position: HUDPosition, in v: NSRect, custom: HUDSpot?) -> HUDSpot {
        switch position {
        case .bottom: return HUDSpot(x: 0.5, y: 30 / v.height)
        case .top: return HUDSpot(x: 0.5, y: (v.height - 8) / v.height, below: true)
        case .left: return HUDSpot(x: 14 / v.width, y: 0.5, align: .leading)
        case .right: return HUDSpot(x: (v.width - 14) / v.width, y: 0.5, align: .trailing)
        case .custom: return custom ?? preset(.bottom, in: v, custom: nil)
        }
    }

    /// Window frame that puts the pill at this spot
    func panelOrigin(in v: NSRect, panel: NSSize) -> NSPoint {
        let ax = v.minX + x * v.width, ay = v.minY + y * v.height
        let originX: CGFloat
        switch align {
        case .leading: originX = ax - Self.side
        case .center: originX = ax - panel.width / 2
        case .trailing: originX = ax + Self.side - panel.width
        }
        return NSPoint(x: originX, y: below ? ay + Self.topPad - panel.height : ay - Self.bottomPad)
    }

    /// Screen rectangle the pill occupies inside a window with this frame
    func pillRect(panel: NSRect, pill: NSSize) -> NSRect {
        let px: CGFloat
        switch align {
        case .leading: px = panel.minX + Self.side
        case .center: px = panel.midX - pill.width / 2
        case .trailing: px = panel.maxX - Self.side - pill.width
        }
        let py = below ? panel.maxY - Self.topPad - pill.height : panel.minY + Self.bottomPad
        return NSRect(x: px, y: py, width: pill.width, height: pill.height)
    }

    /// The spot for a pill dropped here: kept on screen, with messages opening towards the middle
    static func dropped(pill r: NSRect, in v: NSRect) -> HUDSpot {
        let cx = min(max(r.midX, v.minX + r.width / 2 + 4), v.maxX - r.width / 2 - 4)
        let bottom = min(max(r.minY, v.minY + 4), v.maxY - r.height - 2)
        let fx = (cx - v.minX) / v.width
        let align: Align = fx < 0.28 ? .leading : (fx > 0.72 ? .trailing : .center)
        let below = (bottom + r.height / 2 - v.minY) / v.height > 0.55
        let ax = align == .leading ? cx - r.width / 2 : (align == .trailing ? cx + r.width / 2 : cx)
        let ay = below ? bottom + r.height : bottom
        return HUDSpot(x: (ax - v.minX) / v.width, y: (ay - v.minY) / v.height, align: align, below: below)
    }
}

enum HUDPhase: Equatable {
    case hidden
    case recording(handsFree: Bool)
    case transcribing(label: String)
    case done
    case cancelled
    case toast(icon: String, message: String, tone: HUDTone)
}

@MainActor
final class HUDViewModel: ObservableObject {
    @Published var phase: HUDPhase = .hidden
    @Published var style: RecordingWindowStyle = .classic
    @Published var modeName: String = "Голос у текст"
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var levels: [CGFloat] = Array(repeating: 0.08, count: 28)
    @Published var livePreviewText: String = ""
    /// Drives the appear / disappear transition; the panel itself is ordered in and out around it.
    @Published var isShown: Bool = false
    @Published var isOffline: Bool = false
    /// Esc was pressed once and waits for the second press
    @Published var cancelArmed: Bool = false
    @Published var micSilent: Bool = false
    @Published var toEnglish: Bool = false

    /// A new dictation has started while the previous phrase is still being inserted.
    @Published var previousStillWorking = false

    /// The one line shown over a running recording, if anything needs saying
    var recordingNotice: (icon: String, text: String, color: Color)? {
        if cancelArmed { return ("xmark.circle.fill", "Скасувати запис? Esc ще раз", Theme.danger) }
        if micSilent { return ("mic.slash.fill", "Мікрофон мовчить — перевірте звук", Theme.warning) }
        if previousStillWorking { return ("circle.fill", "Попередня фраза ще вставляється", Color(red: 0.894, green: 0.694, blue: 0.353)) }
        return nil
    }
    @Published var reduceMotion: Bool = false
    /// Layout inside the window, follows the chosen spot
    @Published var align: HUDSpot.Align = .center
    @Published var below: Bool = false
    /// Measured size of the pill, needed to remember where it was dropped
    var pillSize = NSSize(width: 300, height: 46)
    /// Real notch geometry of the target screen (zero width when the screen has none)
    @Published var notchWidth: CGFloat = 0
    @Published var notchHeight: CGFloat = 32

    var onStopTap: (() -> Void)?
    var onCancelTap: (() -> Void)?
    var onToastTap: (() -> Void)?

    /// Loudness of the most recent slice of audio, 0…1
    var currentLevel: CGFloat {
        let tail = levels.suffix(4)
        guard !tail.isEmpty else { return 0 }
        return min(1, tail.reduce(0, +) / CGFloat(tail.count))
    }
}

final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // The window is much larger than the pill; its empty part may hang over a screen edge
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    var canDrag: () -> Bool = { false }
    var onDragEnd: () -> Void = {}
    var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }
    private(set) var isDragging = false
    private var grab: (mouse: NSPoint, origin: NSPoint)?

    /// Dragging is handled here, above the SwiftUI content, so it works from any visible part of the window.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            grab = canDrag() ? (mouseLocation(), frame.origin) : nil
        case .leftMouseDragged:
            if let grab {
                let now = mouseLocation()
                let dx = now.x - grab.mouse.x, dy = now.y - grab.mouse.y
                if !isDragging {
                    guard hypot(dx, dy) > 5 else { break }
                    isDragging = true
                    // Release whatever was pressed, far outside, so a drag never counts as a click
                    if let up = NSEvent.mouseEvent(
                        with: .leftMouseUp, location: NSPoint(x: -5000, y: -5000), modifierFlags: [],
                        timestamp: event.timestamp, windowNumber: windowNumber, context: nil,
                        eventNumber: event.eventNumber, clickCount: 0, pressure: 0
                    ) { super.sendEvent(up) }
                }
                setFrameOrigin(NSPoint(x: grab.origin.x + dx, y: grab.origin.y + dy))
                return
            }
        case .leftMouseUp:
            grab = nil
            if isDragging {
                isDragging = false
                onDragEnd()
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }
}

@MainActor
final class FloatingHUDController {
    let model = HUDViewModel()
    private var panel: NonActivatingPanel?
    private var hideToastWorkItem: DispatchWorkItem?
    private var orderOutWorkItem: DispatchWorkItem?

    var position: HUDPosition = .bottom
    var customSpot: HUDSpot?
    /// The pill was dragged somewhere new
    var onMoved: ((HUDSpot) -> Void)?

    init() {}

    /// Shows the pill at the newly chosen place for a moment
    func previewPosition(style: RecordingWindowStyle) {
        showToast(style: style == .none ? .classic : style, icon: "arrow.up.and.down.and.arrow.left.and.right",
                  message: "Вікно запису тепер тут", duration: 1.6)
    }

    private func dragEnded() {
        guard let panel else { return }
        let current = HUDSpot(x: 0, y: 0, align: model.align, below: model.below)
        let pill = current.pillRect(panel: panel.frame, pill: model.pillSize)
        let center = NSPoint(x: pill.midX, y: pill.midY)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) ?? targetScreen() else { return }
        let spot = HUDSpot.dropped(pill: pill, in: screen.visibleFrame)
        position = .custom
        customSpot = spot
        // Same pill, new layout: re-anchor the window around it
        model.align = spot.align
        model.below = spot.below
        panel.setFrameOrigin(spot.panelOrigin(in: screen.visibleFrame, panel: panel.frame.size))
        onMoved?(spot)
    }

    func showRecording(style: RecordingWindowStyle, modeName: String, handsFree: Bool, isOffline: Bool = false) {
        hideToastWorkItem?.cancel()
        model.onToastTap = nil
        model.style = style
        model.modeName = modeName
        model.isOffline = isOffline
        model.livePreviewText = ""
        model.cancelArmed = false
        model.micSilent = false
        model.toEnglish = false
        model.previousStillWorking = false
        setPhase(.recording(handsFree: handsFree))
        if style == .none {
            hidePanelImmediately()
            return
        }
        present()
    }

    func setCancelArmed(_ armed: Bool) {
        withAnimation(Theme.spring) { model.cancelArmed = armed }
        revealForNotice(armed)
    }

    func setMicSilent(_ silent: Bool) {
        withAnimation(Theme.spring) { model.micSilent = silent }
        revealForNotice(silent)
    }

    func showEnglishBadge(modeName: String) {
        withAnimation(Theme.spring) {
            model.toEnglish = true
            model.modeName = modeName
            model.livePreviewText = ""
        }
    }

    /// With the window style «none» there is no pill: bring one up just for the question or warning
    private func revealForNotice(_ show: Bool) {
        guard show, case .recording = model.phase, model.style == .none else { return }
        model.style = .mini
        present()
    }

    func updateHandsFree(_ handsFree: Bool) {
        if case .recording = model.phase {
            setPhase(.recording(handsFree: handsFree))
        }
    }

    func updateWaveform(levels: [CGFloat], elapsed: TimeInterval) {
        model.levels = levels
        model.elapsedSeconds = elapsed
    }

    func updateLivePreview(_ text: String) {
        withAnimation(Theme.spring) {
            model.livePreviewText = text
        }
    }

    func showTranscribing(style: RecordingWindowStyle, label: String = "Розпізнавання…") {
        hideToastWorkItem?.cancel()
        model.onToastTap = nil
        model.style = style
        model.livePreviewText = ""
        setPhase(.transcribing(label: label))
        if style == .none {
            hidePanelImmediately()
            return
        }
        present()
    }

    /// Brief confirmation that the text landed, then the pill leaves on its own.
    func showDone(style: RecordingWindowStyle) {
        showTransient(.done, style: style, duration: 0.7)
    }

    /// Makes a cancelled recording visible instead of the pill just vanishing.
    func showCancelled(style: RecordingWindowStyle) {
        showTransient(.cancelled, style: style, duration: 0.6)
    }

    private func showTransient(_ phase: HUDPhase, style: RecordingWindowStyle, duration: TimeInterval) {
        hideToastWorkItem?.cancel()
        model.onToastTap = nil
        guard style != .none else {
            hide()
            return
        }
        model.style = style
        model.livePreviewText = ""
        setPhase(phase)
        present()
        scheduleHide(after: duration) { $0 == phase }
    }

    func showToast(
        style: RecordingWindowStyle,
        icon: String,
        message: String,
        isWarning: Bool = false,
        duration: TimeInterval = 1.6,
        tone: HUDTone? = nil,
        onTap: (() -> Void)? = nil
    ) {
        hideToastWorkItem?.cancel()
        let resolvedTone = tone ?? (isWarning ? .warning : .success)
        let important = resolvedTone == .warning || resolvedTone == .error
        if style == .none && !important {
            hidePanelImmediately()
            return
        }
        model.style = style == .none ? .mini : style
        model.livePreviewText = ""
        model.onToastTap = onTap
        setPhase(.toast(icon: icon, message: message, tone: resolvedTone))
        present()
        scheduleHide(after: duration) { phase in
            if case .toast = phase { return true }
            return false
        }
    }

    func hide() {
        hideToastWorkItem?.cancel()
        model.onToastTap = nil
        withAnimation(Theme.spring) {
            model.isShown = false
        }
        // Let the exit transition play before the window leaves the screen
        orderOutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, !self.model.isShown else { return }
                self.model.phase = .hidden
                self.model.livePreviewText = ""
                self.model.elapsedSeconds = 0
                self.panel?.orderOut(nil)
            }
        }
        orderOutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: item)
    }

    private func scheduleHide(after duration: TimeInterval, ifStill matches: @escaping (HUDPhase) -> Bool) {
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, matches(self.model.phase) else { return }
                self.hide()
            }
        }
        hideToastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    private func setPhase(_ phase: HUDPhase) {
        if model.isShown {
            withAnimation(Theme.spring) { model.phase = phase }
        } else {
            model.phase = phase
        }
    }

    private func present() {
        orderOutWorkItem?.cancel()
        model.reduceMotion = Theme.reduceMotion
        ensurePanel()
        repositionPanel()
        panel?.orderFrontRegardless()
        guard !model.isShown else { return }
        // Next runloop turn, so SwiftUI sees the hidden state first and animates from it
        DispatchQueue.main.async { [weak self] in
            withAnimation(Theme.spring) {
                self?.model.isShown = true
            }
        }
    }

    private func hidePanelImmediately() {
        orderOutWorkItem?.cancel()
        model.isShown = false
        panel?.orderOut(nil)
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = NonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 170),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = false

        let rootView = FloatingHUDView(vm: model)
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = p.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        p.contentView = hosting
        p.canDrag = { [weak self] in self?.model.style != .notch }
        p.onDragEnd = { [weak self] in
            MainActor.assumeIsolated { self?.dragEnded() }
        }
        panel = p
    }

    /// The screen the user is looking at: the one under the pointer, not the one with the key window.
    private func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func repositionPanel() {
        // A phase change in the middle of a drag must not snatch the window from under the mouse
        guard let panel, !panel.isDragging, let screen = targetScreen() else { return }
        let visible = screen.visibleFrame
        let full = screen.frame

        if model.style == .notch {
            // Real notch geometry: the gap between the two usable strips beside the camera housing
            var notchWidth: CGFloat = 0
            var notchHeight: CGFloat = max(24, full.maxY - visible.maxY)
            if screen.safeAreaInsets.top > 0,
               let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                notchWidth = max(0, full.width - left.width - right.width)
                notchHeight = screen.safeAreaInsets.top
            }
            model.notchWidth = notchWidth
            model.notchHeight = notchHeight
            let width: CGFloat = max(520, notchWidth + 320)
            let height: CGFloat = notchHeight + 64
            panel.setFrame(NSRect(x: full.midX - width / 2.0, y: full.maxY - height, width: width, height: height), display: true)
        } else {
            let size = NSSize(width: 560, height: 170)
            let spot = HUDSpot.preset(position, in: visible, custom: customSpot)
            model.align = spot.align
            model.below = spot.below
            panel.setFrame(NSRect(origin: spot.panelOrigin(in: visible, panel: size), size: size), display: true)
        }
    }
}

// MARK: - Root view

struct FloatingHUDView: View {
    @ObservedObject var vm: HUDViewModel

    var body: some View {
        Group {
            if vm.style == .notch {
                NotchHUDView(vm: vm)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                bottomStack
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: stackAlignment)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var accent: Color {
        if case .recording(let handsFree) = vm.phase, handsFree { return Theme.handsFree }
        return Theme.accent
    }

    private var horizontal: HorizontalAlignment {
        switch vm.align {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private var stackAlignment: Alignment {
        Alignment(horizontal: horizontal, vertical: vm.below ? .top : .bottom)
    }

    private var bottomStack: some View {
        VStack(alignment: horizontal, spacing: 8) {
            if vm.below { measuredPill }
            extras
            if !vm.below { measuredPill }
        }
        .padding(.top, vm.below ? 14 : 0)
        .padding(.bottom, vm.below ? 0 : 22)
        .padding(.horizontal, vm.align == .center ? 0 : 16)
        .scaleEffect(vm.isShown ? 1 : (vm.reduceMotion ? 1 : 0.86), anchor: vm.below ? .top : .bottom)
        .offset(y: vm.isShown || vm.reduceMotion ? 0 : (vm.below ? -14 : 14))
        .opacity(vm.isShown ? 1 : 0)
    }

    private var measuredPill: some View {
        pill.background(GeometryReader { geo in
            Color.clear
                .onAppear { vm.pillSize = geo.size }
                .onChange(of: geo.size) { _, size in vm.pillSize = size }
        })
    }

    @ViewBuilder
    private var extras: some View {
            if let notice = vm.recordingNotice, case .recording = vm.phase {
                HStack(spacing: 8) {
                    Image(systemName: notice.icon)
                        .font(.system(size: notice.icon == "circle.fill" ? 7 : 12.5, weight: .semibold))
                        .foregroundColor(notice.color)
                    Text(notice.text)
                        .font(Theme.font(12.5, strong: true))
                        .foregroundColor(.white.opacity(0.95))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(HUDSurface().clipShape(Capsule(style: .continuous)))
                .overlay(Capsule(style: .continuous).strokeBorder(notice.color.opacity(0.55), lineWidth: 1))
                .transition(.opacity.combined(with: .offset(y: 8)))
            } else if vm.style == .classic, !vm.livePreviewText.isEmpty, case .recording = vm.phase {
                Text(vm.livePreviewText)
                    .font(Theme.font(12.5))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        HUDSurface()
                            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusL, style: .continuous))
                    )
                    .frame(maxWidth: 440)
                    .transition(.opacity.combined(with: .offset(y: 8)))
            }
    }

    /// One capsule that changes size and content between states instead of being swapped out.
    private var pill: some View {
        let level: CGFloat = isRecording ? vm.currentLevel : 0
        return pillContent
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
            .background(pillBackground(level: level))
            .contentShape(Capsule())
            .onTapGesture { handleTap() }
            .animation(.easeOut(duration: 0.12), value: level)
    }

    private func pillBackground(level: CGFloat) -> some View {
        // Edge light that breathes with the voice; grey when there is no network
        let glowOpacity: Double = vm.reduceMotion ? 0.18 : 0.14 + 0.5 * Double(level)
        let glowRadius: CGFloat = vm.reduceMotion ? 8 : 6 + 16 * level
        let surface = HUDSurface()
            .clipShape(Capsule(style: .continuous))
        let rim = Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        return surface
            .overlay(rim)
            .shadow(color: glowColor.opacity(glowOpacity), radius: glowRadius)
            .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
    }

    private var isRecording: Bool {
        if case .recording = vm.phase { return true }
        return false
    }

    private var glowColor: Color {
        switch vm.phase {
        case .recording: return vm.isOffline ? Theme.offline : accent
        case .cancelled: return Theme.danger
        case .toast(_, _, let tone): return tone == .neutral ? .clear : tone.color
        default: return Theme.accent
        }
    }

    private func handleTap() {
        switch vm.phase {
        case .recording:
            if vm.style == .mini { vm.onStopTap?() }
        case .toast:
            vm.onToastTap?()
        default:
            break
        }
    }

    @ViewBuilder
    private var pillContent: some View {
        switch vm.phase {
        case .hidden:
            Color.clear.frame(width: 44, height: 26)

        case .recording(let handsFree):
            if vm.style == .mini {
                miniRecording(handsFree: handsFree)
                    .transition(.opacity)
            } else {
                classicRecording(handsFree: handsFree)
                    .transition(.opacity)
            }

        case .transcribing(let label):
            HStack(spacing: 10) {
                ThinkingDots(tint: Theme.accent, animated: !vm.reduceMotion)
                Text(label)
                    .font(Theme.font(Theme.body, strong: true))
                    .foregroundColor(.white.opacity(0.92))
            }
            .padding(.horizontal, 4)
            .transition(.opacity)

        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(Theme.accent)
                .frame(width: 26, height: 26)
                .transition(.scale(scale: 0.4).combined(with: .opacity))

        case .cancelled:
            HStack(spacing: 7) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                Text("Скасовано")
                    .font(Theme.font(12.5, strong: true))
            }
            .foregroundColor(Theme.danger)
            .padding(.horizontal, 2)
            .transition(.opacity)

        case .toast(let icon, let message, let tone):
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tone.color)
                Text(message)
                    .font(Theme.font(12.5, strong: true))
                    .foregroundColor(.white.opacity(0.94))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if vm.onToastTap != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            // Short notes hug their text; long errors wrap to two lines at a fixed width
            .frame(width: message.count > 48 ? 400 : nil)
            .fixedSize(horizontal: message.count <= 48, vertical: false)
            .padding(.horizontal, 2)
            .transition(.opacity)
        }
    }

    private func classicRecording(handsFree: Bool) -> some View {
        let tint = handsFree ? Theme.handsFree : Theme.accent
        return HStack(spacing: 12) {
            Button(action: { vm.onStopTap?() }) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.20))
                        .frame(width: 28, height: 28)
                    Image(systemName: handsFree ? "lock.fill" : "mic.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(tint)
                }
            }
            .buttonStyle(.plain)
            .help(handsFree ? "Запис без рук (натисніть, щоб завершити)" : "Йде запис")
            .accessibilityLabel("Завершити запис")

            WaveformBarsView(levels: vm.levels, tint: tint, barCount: 18, height: 22)
                .frame(width: 96, height: 24)

            Text(vm.modeName)
                .font(Theme.font(13, strong: true))
                .foregroundColor(.white.opacity(0.94))
                .lineLimit(1)
                .frame(maxWidth: 130)

            Text(formatElapsed(vm.elapsedSeconds))
                .font(Theme.digits(12.5))
                .foregroundColor(.white.opacity(0.88))
                .frame(minWidth: 34, alignment: .leading)

            if vm.toEnglish {
                Text("EN")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.opacity(0.18)))
                    .help("Ця диктовка вставиться англійською")
            }

            if vm.isOffline {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.offline)
                    .help("Немає мережі — працює локальна модель")
            }

            Button(action: { vm.onCancelTap?() }) {
                Text("esc")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                    )
            }
            .buttonStyle(.plain)
            .help("Скасувати запис (Esc)")
            .accessibilityLabel("Скасувати запис")
        }
    }

    private func miniRecording(handsFree: Bool) -> some View {
        let tint = handsFree ? Theme.handsFree : Theme.accent
        return HStack(spacing: 9) {
            Circle()
                .fill(vm.isOffline ? Theme.offline : tint)
                .frame(width: 7, height: 7)
            WaveformBarsView(levels: Array(vm.levels.suffix(14)), tint: tint, barCount: 14, height: 16)
                .frame(width: 82, height: 18)
            Text(formatElapsed(vm.elapsedSeconds))
                .font(Theme.digits(11.5))
                .foregroundColor(.white.opacity(0.82))
        }
    }
}

func formatElapsed(_ sec: TimeInterval) -> String {
    let s = max(0, Int(sec))
    return String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Notch HUD: grows out of the camera housing and retreats into it

struct NotchHUDView: View {
    @ObservedObject var vm: HUDViewModel

    private var hasNotch: Bool { vm.notchWidth > 0 }
    private let wing: CGFloat = 96

    private var showsLowerRow: Bool {
        switch vm.phase {
        case .transcribing, .toast, .cancelled, .done: return true
        case .recording: return vm.recordingNotice != nil || vm.toEnglish
        default: return false
        }
    }

    var body: some View {
        let core = hasNotch ? vm.notchWidth : 120
        let fullWidth = core + wing * 2
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0, bottomLeadingRadius: 16, bottomTrailingRadius: 16, topTrailingRadius: 0,
            style: .continuous
        )
        let tint = accent
        return VStack(spacing: 0) {
            // Row beside the notch: wave on the left wing, time and cancel on the right
            HStack(spacing: 0) {
                leftWing(tint: tint)
                    .frame(width: wing, height: vm.notchHeight)
                Color.clear.frame(width: core, height: vm.notchHeight)
                rightWing
                    .frame(width: wing, height: vm.notchHeight)
            }
            if showsLowerRow {
                lowerRow
                    .frame(minHeight: 30)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }
        }
        .frame(width: fullWidth)
        .background(
            shape.fill(Color.black)
                .shadow(color: glowColor.opacity(0.10 + 0.4 * Double(isRecording ? vm.currentLevel : 0)), radius: 12, y: 3)
        )
        .clipShape(shape)
        // Collapsed state has exactly the notch's own width, so the HUD reads as the notch widening
        .scaleEffect(
            x: vm.isShown ? 1 : (vm.reduceMotion ? 1 : max(0.3, core / fullWidth)),
            y: vm.isShown || vm.reduceMotion ? 1 : 0.6,
            anchor: .top
        )
        .opacity(vm.isShown ? 1 : (hasNotch && !vm.reduceMotion ? 0.0 : 0))
        .contentShape(Rectangle())
        .onTapGesture { if case .toast = vm.phase { vm.onToastTap?() } }
    }

    private var isRecording: Bool {
        if case .recording = vm.phase { return true }
        return false
    }

    private var accent: Color {
        if case .recording(let handsFree) = vm.phase, handsFree { return Theme.handsFree }
        return Theme.accent
    }

    private var glowColor: Color {
        switch vm.phase {
        case .cancelled: return Theme.danger
        case .toast(_, _, let tone): return tone.color
        default: return vm.isOffline ? Theme.offline : accent
        }
    }

    @ViewBuilder
    private func leftWing(tint: Color) -> some View {
        if isRecording {
            HStack(spacing: 7) {
                Circle()
                    .fill(vm.isOffline ? Theme.offline : tint)
                    .frame(width: 7, height: 7)
                WaveformBarsView(levels: Array(vm.levels.suffix(10)), tint: tint, barCount: 10, height: 16)
                    .frame(width: 56, height: 18)
            }
            .transition(.opacity)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var rightWing: some View {
        if isRecording {
            HStack(spacing: 8) {
                Text(formatElapsed(vm.elapsedSeconds))
                    .font(Theme.digits(12))
                    .foregroundColor(.white.opacity(0.92))
                Button(action: { vm.onCancelTap?() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Скасувати запис (Esc)")
                .accessibilityLabel("Скасувати запис")
            }
            .transition(.opacity)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var lowerRow: some View {
        switch vm.phase {
        case .transcribing(let label):
            HStack(spacing: 9) {
                ThinkingDots(tint: Theme.accent, animated: !vm.reduceMotion)
                Text(label)
                    .font(Theme.font(12, strong: true))
                    .foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
            }
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Theme.accent)
        case .cancelled:
            Label("Скасовано", systemImage: "xmark")
                .font(Theme.font(12, strong: true))
                .foregroundColor(Theme.danger)
        case .toast(let icon, let message, let tone):
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(tone.color)
                Text(message)
                    .font(Theme.font(11.5, strong: true))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
        case .recording:
            if let notice = vm.recordingNotice {
                Label(notice.text, systemImage: notice.icon)
                    .font(Theme.font(11.5, strong: true))
                    .foregroundColor(notice.color)
            } else {
                Text("Вставиться англійською")
                    .font(Theme.font(11.5, strong: true))
                    .foregroundColor(.white.opacity(0.85))
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - Pieces

/// Three dots that rise in turn while the text is being recognised.
struct ThinkingDots: View {
    let tint: Color
    var animated: Bool = true

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                dots(time: timeline.date.timeIntervalSinceReferenceDate)
            }
        } else {
            dots(time: nil)
        }
    }

    private func dots(time: TimeInterval?) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { idx in
                let lift: CGFloat = {
                    guard let time else { return 0 }
                    let phase = time * 5.2 - Double(idx) * 0.7
                    return CGFloat(max(0, sin(phase))) * 4
                }()
                Circle()
                    .fill(tint.opacity(time == nil ? 0.9 : 0.55 + 0.45 * Double(lift / 4)))
                    .frame(width: 5, height: 5)
                    .offset(y: -lift)
            }
        }
        .frame(height: 14)
    }
}

struct WaveformBarsView: View {
    let levels: [CGFloat]
    let tint: Color
    let barCount: Int
    let height: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<barCount, id: \.self) { idx in
                let val = sampleLevel(at: idx)
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.55 + 0.45 * Double(min(1, val * 1.4))))
                    .frame(width: 2.8, height: max(3.5, val * height))
                    .animation(.easeOut(duration: 0.09), value: val)
            }
        }
        .accessibilityHidden(true)
    }

    private func sampleLevel(at idx: Int) -> CGFloat {
        guard !levels.isEmpty else { return 0.1 }
        let mapped = min(levels.count - 1, max(0, idx * levels.count / max(1, barCount)))
        return levels[mapped]
    }
}
