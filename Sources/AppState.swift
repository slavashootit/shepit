import Foundation
import AppKit
import ApplicationServices
import AVFoundation
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class AppState: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = AppState()
    // The certificate is "Kadr Dev": build.sh signs with it, and so must every release zip.
    let updater = Updater(.init(repo: "slavashootit/shepit", bundleID: "ua.slava.shepit", assetSuffix: ".zip",
                                releaseCertificates: ["0acb1c46de74d11b11da98b935a0464cea574b0b"]))
    static var snapshotMode = false
    /// Example phrases for off-screen screenshots only. Never written to the real history.
    static var snapshotSamples: [RecordingItem] = []

    enum SessionPhase: Equatable {
        case idle
        case recording(handsFree: Bool)
        case transcribing
    }

    @Published var settings: ShepitSettings {
        didSet {
            StorageManager.shared.saveSettings(settings)
            hotkeyManager.settings = settings
            applyAppearance()
        }
    }

    /// Kept in UserDefaults, not settings.json: it changes by dragging, and older builds must not drop it
    @Published var hudPosition: HUDPosition = HUDPosition(rawValue: UserDefaults.standard.string(forKey: "hudPosition") ?? "") ?? .bottom {
        didSet {
            UserDefaults.standard.set(hudPosition.rawValue, forKey: "hudPosition")
            hud.position = hudPosition
        }
    }

    @Published var selectedSection: AppSection = .home
    @Published var statRange: StatRange = .allTime {
        didSet { reloadStats() }
    }

    @Published var sessionPhase: SessionPhase = .idle {
        didSet {
            guard sessionPhase != oldValue else { return }
            engine.setRecording(isRecordingNow)
        }
    }
    @Published var inputDevices: [AudioInputDevice] = []
    @Published var historyItems: [RecordingItem] = []
    @Published var historySearch: String = "" {
        didSet { reloadHistory() }
    }
    @Published var stats: DashboardStats = .empty
    @Published var workerStatus = WorkerStatusInfo()
    @Published var isOnline: Bool = true

    @Published var hasMicPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    /// Since macOS 27.3 the permission may cover only the apps the user picked.
    @Published var pastesOnlyIntoChosenApps: Bool = false
    @Published var launchOnLogin: Bool = false

    @Published var playingItemID: String? = nil
    @Published var capturingShortcutTarget: String? = nil
    @Published var statusBannerMessage: String? = nil

    // UI transient state (avoids SwiftUIMacros dependency on CommandLineTools-only setups)
    @Published var uiShowBaselinePopover: Bool = false
    @Published var uiHoveredDayKey: String? = nil
    @Published var uiHoveredSection: AppSection? = nil
    @Published var uiHoveredQuickAction: String? = nil
    @Published var uiHoveredHistoryID: String? = nil
    @Published var uiChartAppeared: Bool = false
    /// Deleted from the list but still restorable for a few seconds
    @Published var uiPendingDeleteItem: RecordingItem? = nil
    @Published var uiModePendingDeleteID: String? = nil
    @Published var vocabSuggestions: [VocabSuggestion] = []
    @Published var uiEditingModeID: String = ""
    @Published var uiNewVocabWord: String = ""
    @Published var uiNewReplFrom: String = ""
    @Published var uiNewReplTo: String = ""
    @Published var uiCopiedItemID: String? = nil
    @Published var uiIsDropTargeted: Bool = false
    /// Which day the desk is showing. Empty means the newest day.
    @Published var deskDayKey: String = ""
    /// Which phrase of the day is shown large. Empty means the latest one.
    @Published var deskFocusID: String = ""
    /// Which row of the menu-bar card is open: "", "mode" or "mic".
    @Published var uiGroqKeyInput: String = ""
    @Published var uiGeminiKeyInput: String = ""
    @Published var uiShowGroqKeyEditor: Bool = false
    @Published var uiShowGeminiKeyEditor: Bool = false
    @Published var isInstallingModel: Bool = false
    @Published var modelInstallStage: String = ""
    @Published var modelInstallProgress: Double = 0.0

    private var downloadProgressObs: NSKeyValueObservation?
    private var activeDownloadTask: URLSessionDownloadTask?

    let storage = StorageManager.shared
    let recorder = AudioRecorder()
    let engine = TranscriptionEngine()
    let hud = FloatingHUDController()
    let editLearner = EditLearner()
    lazy var hotkeyManager = HotkeyManager(settings: settings)

    private var activeRecordingURL: URL?
    private var targetAppAtStart: NSRunningApplication?
    private var targetWindowAtStart: AXUIElement?
    private var activeSessionMode: ShepitMode?
    private var activeSessionContext: [String: Any]?
    private var previewTimer: Timer?
    private var previewInFlight = false
    private var audioPlayer: AVAudioPlayer?
    private var permissionPollTimer: Timer?

    var onMenuStateChanged: (() -> Void)?
    var onVoiceLevelChanged: ((CGFloat) -> Void)?
    var onOpenMainWindowRequested: ((AppSection?) -> Void)?

    private override init() {
        let loaded = StorageManager.shared.loadSettings()
        self.settings = loaded
        super.init()

        if !settings.didImportSuperwhisper {
            let imported = storage.importLegacySuperwhisperIfPresent()
            if imported.importedStats > 0 || imported.importedHistory > 0 {
                settings.didImportSuperwhisper = true
            }
        }

        storage.pruneExpiredAudio(retention: settings.audioRetention)
        refreshDevices()
        refreshPermissions()
        refreshLaunchOnLoginState()
        reloadStats()
        reloadHistory()
        applyAppearance()
        wireCallbacks()

        // Snapshot tool renders screens off-screen: no hotkeys, no recognition worker, no network watcher
        guard !AppState.snapshotMode else { return }

        recoverUnfinishedRecordings()

        hotkeyManager.start()
        engine.start()

        NetworkMonitor.shared.onChange = { [weak self] online in
            Task { @MainActor in
                guard let self else { return }
                self.isOnline = online
                self.engine.isOnline = online
                self.onMenuStateChanged?()
                if online {
                    // Give the connection a moment to settle before catching up on offline records
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                        self?.redoOfflineItems()
                    }
                }
            }
        }
        NetworkMonitor.shared.start()
        refreshVocabSuggestions()

        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
            }
        }
    }

    private func wireCallbacks() {
        hud.position = hudPosition
        hud.customSpot = Self.loadHUDSpot()
        hud.onMoved = { [weak self] spot in
            UserDefaults.standard.set([Double(spot.x), Double(spot.y), Double(spot.align.rawValue), spot.below ? 1.0 : 0.0], forKey: "hudSpot")
            self?.hudPosition = .custom
        }

        recorder.onDevicesChanged = { [weak self] in
            Task { @MainActor in self?.refreshDevices() }
        }

        recorder.onWaveformUpdate = { [weak self] levels, elapsed in
            Task { @MainActor in
                self?.hud.updateWaveform(levels: levels, elapsed: elapsed)
                self?.trackSilence(levels: levels)
                self?.onVoiceLevelChanged?(self?.hud.model.currentLevel ?? 0)
            }
        }

        engine.onStatusUpdate = { [weak self] st in
            Task { @MainActor in
                self?.workerStatus = st
                self?.onMenuStateChanged?()
            }
        }

        hud.model.onStopTap = { [weak self] in
            Task { @MainActor in self?.stopAndTranscribe() }
        }
        hud.model.onCancelTap = { [weak self] in
            Task { @MainActor in self?.requestCancel() }
        }
        hotkeyManager.onTranslateRequested = { [weak self] in
            Task { @MainActor in self?.switchSessionToEnglish() }
        }
        editLearner.onCorrections = { [weak self] found in
            Task { @MainActor in self?.learnFromUserEdits(found) }
        }
        recorder.onMicSilence = { [weak self] silent in
            Task { @MainActor in self?.hud.setMicSilent(silent) }
        }

        hotkeyManager.onStartPTTRequested = { [weak self] in
            Task { @MainActor in self?.startRecording(handsFree: false) }
        }
        hotkeyManager.onLockHandsFreeRequested = { [weak self] in
            Task { @MainActor in self?.lockHandsFree() }
        }
        hotkeyManager.onStopRequested = { [weak self] heldMs in
            Task { @MainActor in self?.stopAndTranscribe(heldMs: heldMs) }
        }
        hotkeyManager.onCancelRequested = { [weak self] in
            Task { @MainActor in self?.requestCancel() }
        }
        hotkeyManager.onSilentAbortRequested = { [weak self] in
            Task { @MainActor in self?.cancelRecording(silent: true) }
        }
        hotkeyManager.onCycleModeRequested = { [weak self] in
            Task { @MainActor in self?.cycleActiveMode() }
        }
    }

    private static func loadHUDSpot() -> HUDSpot? {
        guard let v = UserDefaults.standard.array(forKey: "hudSpot") as? [Double], v.count == 4 else { return nil }
        return HUDSpot(x: v[0], y: v[1], align: HUDSpot.Align(rawValue: Int(v[2])) ?? .center, below: v[3] == 1)
    }

    /// Chosen in Settings
    func chooseHUDPosition(_ position: HUDPosition) {
        hudPosition = position
        hud.previewPosition(style: settings.recordingWindowStyle)
    }

    // MARK: - Appearance & System Settings

    func applyAppearance() {
        switch settings.theme {
        case .auto:
            NSApp?.appearance = nil
        case .light:
            NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func refreshPermissions() {
        let micAuth = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let access = AppControl.access
        let axAuth = access != .none
        let limited = access == .chosenApps
        if micAuth != hasMicPermission || axAuth != hasAccessibilityPermission || limited != pastesOnlyIntoChosenApps {
            hasMicPermission = micAuth
            hasAccessibilityPermission = axAuth
            pastesOnlyIntoChosenApps = limited
        }
    }

    func requestMicPermission() {
        AudioRecorder.checkMicrophonePermission { [weak self] granted in
            self?.hasMicPermission = granted
            if !granted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func requestAccessibility() {
        guard AppControl.needsGuide else { return AppControl.openSettings() }
        NSApp.activate(ignoringOtherApps: true)
        if Self.accessGuide(again: AppControl.access == .chosenApps).runModal() == .alertFirstButtonReturn {
            AppControl.openSettings()
        }
    }

    /// Since macOS 27.3 the app is added to the list by hand, past five warnings: say what to press there.
    static func accessGuide(again: Bool) -> NSAlert {
        let name = AppControl.settingName
        let first = again
            ? "Виберіть «Шепіт» у списку, приберіть його кнопкою «−» і додайте знову кнопкою «+»."
            : "Натисніть «+» і виберіть «Шепіт»."
        let guide = NSAlert()
        guide.messageText = "Дозвольте Шепоту вставляти текст"
        guide.informativeText = "Відкриється розділ «\(name.uk)» (\(name.en)).\n\n1. \(first)\n"
            + "2. Натисніть «Обхід системних захистів» (Override System Protections), а не «Оберіть програми». "
            + "Якщо вибрати лише окремі програми, у решту текст не вставиться.\n"
            + "3. Підтвердьте попередження і введіть пароль.\n\n"
            + "macOS так попереджає про кожну програму, що керує іншими. Шепоту потрібно це, щоб чути клавішу запису "
            + "й вставляти текст там, де стоїть курсор."
        guide.addButton(withTitle: "Відкрити параметри")
        guide.addButton(withTitle: "Пізніше")
        return guide
    }

    func refreshLaunchOnLoginState() {
        if #available(macOS 13.0, *) {
            launchOnLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    func setLaunchOnLogin(_ enabled: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {}
            refreshLaunchOnLoginState()
        }
    }

    // MARK: - Microphones

    func refreshDevices() {
        inputDevices = AudioRecorder.listInputDevices()
        onMenuStateChanged?()
    }

    var currentMicrophoneDisplayName: String {
        if settings.selectedMicUID.isEmpty {
            if let def = inputDevices.first(where: \.isDefault) {
                return "\(def.name) (Типовий)"
            }
            return "Системний мікрофон"
        }
        if let found = inputDevices.first(where: { $0.uid == settings.selectedMicUID }) {
            return found.isDefault ? "\(found.name) (Типовий)" : found.name
        }
        if let def = inputDevices.first(where: \.isDefault) {
            return "\(def.name) (Типовий)"
        }
        return "Системний мікрофон"
    }

    // MARK: - Shortcut Capture for UI

    func beginCapturingShortcut(for target: String) {
        capturingShortcutTarget = target
        hotkeyManager.shortcutCaptureHandler = { [weak self] binding in
            Task { @MainActor in
                guard let self else { return }
                switch target {
                case "ptt":
                    self.settings.pushToTalkShortcut = binding
                case "toggle":
                    self.settings.toggleShortcut = binding
                case "mode":
                    self.settings.changeModeShortcut = binding
                default:
                    break
                }
                self.endCapturingShortcut()
            }
        }
    }

    func endCapturingShortcut() {
        capturingShortcutTarget = nil
        hotkeyManager.shortcutCaptureHandler = nil
    }

    // MARK: - Recording Flow

    func toggleRecordingFromMenuOrButton() {
        switch sessionPhase {
        case .idle, .transcribing:
            startRecording(handsFree: true)
        case .recording:
            stopAndTranscribe()
        }
    }

    /// How many phrases are still being recognised. A new recording may start while this is above zero.
    private var inflightTranscriptions = 0
    private var isRecordingNow: Bool {
        if case .recording = sessionPhase { return true }
        return false
    }

    /// The little recording window must stay while another phrase is still being spoken or recognised.
    private func hudMustStay() -> Bool {
        isRecordingNow || isTailingStop || inflightTranscriptions > 0
    }
    /// The key is up, but the microphone stays open a moment so the last word is not cut.
    private var isTailingStop = false
    private var stopTail: DispatchWorkItem?
    /// When the key went down. The accidental-tap check uses this, not the file length.
    private var holdStartedAt: Date?
    private var heldMsForCommit: Double = 0

    func startRecording(handsFree: Bool) {
        if isTailingStop {
            stopTail?.cancel()
            stopTail = nil
            isTailingStop = false
            commitStopAndTranscribe()
        }
        if case .recording = sessionPhase { return }

        let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if authStatus == .notDetermined {
            AudioRecorder.checkMicrophonePermission { [weak self] granted in
                guard let self, granted else { return }
                self.hasMicPermission = true
            }
            return
        } else if authStatus != .authorized {
            hud.showToast(style: settings.recordingWindowStyle, icon: "mic.slash.fill", message: "Надайте доступ до мікрофона в Налаштуваннях", isWarning: true, duration: 2.6)
            onOpenMainWindowRequested?(.configuration)
            return
        }

        // The previous text is as corrected as it is going to be
        editLearner.finish()

        // Capture frontmost app before recording starts
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
            targetAppAtStart = front
            targetWindowAtStart = front.flatMap { TextInserter.focusedWindow(of: $0) }
        }

        // Pick mode: app-specific override if configured, otherwise active mode
        let chosenMode: ShepitMode
        if let bID = targetAppAtStart?.bundleIdentifier,
           let matchedMode = settings.modes.first(where: { $0.activationBundleIDs.contains(bID) }) {
            chosenMode = matchedMode
        } else {
            chosenMode = settings.activeMode
        }
        activeSessionMode = chosenMode

        // Load the recogniser while the person speaks; it sleeps between dictations to free memory
        engine.wake()

        // Open the microphone before the slow look at the front window, so the first word is not lost.
        let behind = inflightTranscriptions > 0
        // Counted from here: opening the microphone is part of the time the user holds the key
        holdStartedAt = Date()
        do {
            var micUID = settings.selectedMicUID
            if settings.macMicWithBluetooth ?? true,
               AudioRecorder.isBluetooth(AudioRecorder.resolveInputDevice(preferredUID: micUID)),
               let builtIn = AudioRecorder.builtInMicUID() {
                micUID = builtIn
            }
            let wavURL = try recorder.startRecording(preferredUID: micUID)
            activeRecordingURL = wavURL
        } catch {
            hud.showToast(style: settings.recordingWindowStyle, icon: "exclamationmark.triangle.fill", message: error.localizedDescription, isWarning: true)
            return
        }

        if settings.contextAwareness {
            let ctx = TextInserter.captureActiveContext(targetApp: targetAppAtStart)
            var dict: [String: Any] = [:]
            if !ctx.selectedText.isEmpty { dict["selected_text"] = ctx.selectedText }
            if !ctx.surroundingText.isEmpty { dict["surrounding_text"] = ctx.surroundingText }
            if !ctx.appName.isEmpty { dict["app_name"] = ctx.appName }
            if !ctx.appBundleID.isEmpty { dict["app_bundle"] = ctx.appBundleID }
            activeSessionContext = dict.isEmpty ? nil : dict
        } else {
            activeSessionContext = nil
        }

        if !behind {
            MediaPlaybackController.shared.beginRecording(behavior: settings.playbackBehavior)
        }

        lastVoiceAt = Date()
        sessionPhase = .recording(handsFree: handsFree)
        hotkeyManager.isRecordingActive = true
        hotkeyManager.isHandsFreeLocked = handsFree

        SoundFX.shared.play(.start, style: settings.soundEffectStyle, volume: settings.soundVolume)
        hud.showRecording(style: settings.recordingWindowStyle, modeName: chosenMode.name, handsFree: handsFree, isOffline: !isOnline)
        if behind {
            hud.model.previousStillWorking = true
        }
        onMenuStateChanged?()

        if chosenMode.realtimePreview && settings.recordingWindowStyle == .classic {
            startLivePreviewTimer()
        }
    }

    func lockHandsFree() {
        guard case .recording(let hf) = sessionPhase, !hf else { return }
        sessionPhase = .recording(handsFree: true)
        lastVoiceAt = Date()
        hotkeyManager.isHandsFreeLocked = true
        hud.updateHandsFree(true)
        onMenuStateChanged?()
    }

    private var cancelConfirmUntil = Date.distantPast
    private static let cancelConfirmWindow: TimeInterval = 3.0

    /// Esc (or the esc button): the first press only asks, the second one within 3 s throws the recording away.
    func requestCancel() {
        if isTailingStop {
            stopTail?.cancel()
            stopTail = nil
            isTailingStop = false
            cancelRecording(silent: false)
            return
        }
        guard case .recording = sessionPhase else { return }
        if Date() < cancelConfirmUntil {
            hotkeyManager.markCancelled()
            cancelRecording(silent: false)
            return
        }
        // With the pill switched off the question would be invisible — show it anyway
        let until = Date().addingTimeInterval(Self.cancelConfirmWindow)
        cancelConfirmUntil = until
        hud.setCancelArmed(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cancelConfirmWindow) { [weak self] in
            guard let self, self.cancelConfirmUntil == until else { return }
            self.hud.setCancelArmed(false)
        }
    }

    /// ⌃ together with the dictation key: translate just this one, the chosen mode stays as it was
    func switchSessionToEnglish() {
        guard case .recording = sessionPhase,
              let mode = settings.modes.first(where: { $0.llmMode == "translate_en" }),
              activeSessionMode?.id != mode.id else { return }
        activeSessionMode = mode
        stopLivePreviewTimer()
        hud.showEnglishBadge(modeName: mode.name)
    }

    /// A crash or a power cut leaves the temporary recording behind: move it into History instead of losing it.
    func recoverUnfinishedRecordings() {
        let tmp = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        for url in files where url.lastPathComponent.hasPrefix("shepit_live_") && url.pathExtension == "wav" {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let durationMs = Double(max(0, (values?.fileSize ?? 0) - 44)) / 32.0 // 16 kHz mono PCM16
            guard durationMs >= 1500 else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            let id = UUID().uuidString
            let saved = storage.archiveWAVToM4A(wavURL: url, id: id, retention: .oneWeek)
            guard !saved.isEmpty else { continue }
            storage.saveRecording(RecordingItem(
                id: id,
                timestamp: values?.contentModificationDate ?? Date(),
                durationMs: durationMs,
                wordCount: 0,
                charCount: 0,
                processingMs: 0,
                appName: "",
                appBundleID: "",
                modeName: settings.activeMode.name,
                engineUsed: RecordingItem.failedEngineLabel,
                text: "[Диктування перервалося — аудіо збережено, натисніть «Повторити»]",
                rawText: "",
                audioFile: saved,
                noVoice: false,
                fromFile: false,
                groqAssisted: false
            ))
            reloadHistory()
        }
    }

    func cancelRecording(silent: Bool) {
        guard case .recording = sessionPhase else { return }
        cancelConfirmUntil = .distantPast
        stopLivePreviewTimer()
        recorder.cancelRecording()
        activeRecordingURL = nil
        hotkeyManager.isRecordingActive = false
        hotkeyManager.isHandsFreeLocked = false
        if inflightTranscriptions > 0 {
            sessionPhase = .transcribing
            hud.showTranscribing(style: settings.recordingWindowStyle, label: "Розпізнавання…")
        } else {
            sessionPhase = .idle
            MediaPlaybackController.shared.endRecording(behavior: settings.playbackBehavior)
            if silent {
                hud.hide()
            } else {
                hud.showCancelled(style: settings.recordingWindowStyle)
                SoundFX.shared.play(.cancel, style: settings.soundEffectStyle, volume: settings.soundVolume)
            }
        }
        onMenuStateChanged?()
    }

    func stopAndTranscribe(heldMs: Double? = nil) {
        guard case .recording = sessionPhase, !isTailingStop else { return }
        stopLivePreviewTimer()
        cancelConfirmUntil = .distantPast
        // The key is already up. Keep the microphone a moment so the last syllable is kept,
        // but let a new press start the next phrase immediately.
        hotkeyManager.isRecordingActive = false
        hotkeyManager.isHandsFreeLocked = false
        heldMsForCommit = heldMs ?? Date().timeIntervalSince(holdStartedAt ?? Date()) * 1000
        isTailingStop = true
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isTailingStop else { return }
            self.isTailingStop = false
            self.stopTail = nil
            self.commitStopAndTranscribe()
        }
        stopTail = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    private func commitStopAndTranscribe() {
        guard case .recording = sessionPhase else { return }
        let (wavURL, durationMs) = recorder.stopRecording()
        hotkeyManager.isRecordingActive = false
        hotkeyManager.isHandsFreeLocked = false

        // Accidental taps are judged by how long the key was held, not by the file
        // (the file also contains the short tail after the key goes up).
        guard let wavURL, SpeechRules.shouldKeepPhrase(heldMs: heldMsForCommit) else {
            if let wavURL { try? FileManager.default.removeItem(at: wavURL) }
            if inflightTranscriptions > 0 {
                sessionPhase = .transcribing
                hud.showTranscribing(style: settings.recordingWindowStyle, label: "Розпізнавання…")
            } else {
                sessionPhase = .idle
                MediaPlaybackController.shared.endRecording(behavior: settings.playbackBehavior)
                if wavURL == nil && SpeechRules.shouldKeepPhrase(heldMs: heldMsForCommit) {
                    hud.showToast(style: settings.recordingWindowStyle, icon: "mic.slash.fill", message: "Мікрофон не встиг увімкнутися — спробуйте ще раз", isWarning: true, duration: 2.6)
                } else {
                    hud.hide()
                }
            }
            onMenuStateChanged?()
            return
        }

        SoundFX.shared.play(.stop, style: settings.soundEffectStyle, volume: settings.soundVolume)
        inflightTranscriptions += 1
        sessionPhase = .transcribing
        let mode = activeSessionMode ?? settings.activeMode
        let label = mode.llmMode.isEmpty ? "Розпізнавання…" : "Розпізнавання й обробка…"
        hud.showTranscribing(style: settings.recordingWindowStyle, label: label)
        onMenuStateChanged?()

        let capturedApp = targetAppAtStart
        let capturedWindow = targetWindowAtStart
        let appName = capturedApp?.localizedName ?? ""
        let appBundle = capturedApp?.bundleIdentifier ?? ""
        let capturedContext = activeSessionContext

        engine.transcribe(audioURL: wavURL, mode: mode, settings: settings, context: capturedContext, isFile: false, heldMs: heldMsForCommit) { [weak self] result in
            guard let self else { return }
            self.inflightTranscriptions = max(0, self.inflightTranscriptions - 1)
            let recordingNow = self.isRecordingNow
            if recordingNow {
                self.hud.model.previousStillWorking = self.inflightTranscriptions > 0
            } else if self.inflightTranscriptions > 0 {
                self.sessionPhase = .transcribing
                self.hud.showTranscribing(style: self.settings.recordingWindowStyle, label: "Розпізнавання…")
            } else {
                self.sessionPhase = .idle
                MediaPlaybackController.shared.endRecording(behavior: self.settings.playbackBehavior)
            }
            self.onMenuStateChanged?()

            switch result {
            case .success(let resp):
                if resp.noVoice || resp.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? FileManager.default.removeItem(at: wavURL)
                    if durationMs >= 750 {
                        let emptyItem = RecordingItem(
                            id: UUID().uuidString,
                            timestamp: Date(),
                            durationMs: durationMs,
                            wordCount: 0,
                            charCount: 0,
                            processingMs: resp.processingMs,
                            appName: appName,
                            appBundleID: appBundle,
                            modeName: mode.name,
                            engineUsed: resp.engineUsed,
                            text: "",
                            rawText: "",
                            audioFile: "",
                            noVoice: true,
                            fromFile: false,
                            groqAssisted: false
                        )
                        self.storage.saveRecording(emptyItem)
                        self.reloadHistory()
                    }
                    if !self.hudMustStay() {
                        self.hud.showToast(style: self.settings.recordingWindowStyle, icon: "waveform.slash", message: "Голосу не виявлено", duration: 1.2, tone: .neutral)
                    }
                    return
                }

                let finalText = resp.text
                self.learnCorrections(resp.corrections)
                let words = finalText.split(whereSeparator: \.isWhitespace).count
                let recID = UUID().uuidString

                TextInserter.insertText(
                    finalText,
                    autoPaste: mode.autoPaste,
                    restorePreviousClipboard: self.settings.restorePreviousClipboard && !self.settings.keepClipboardCopy,
                    targetApp: capturedApp,
                    targetWindow: capturedWindow
                ) { [weak self] result in
                    guard let self else { return }
                    let pastedViaAX = result == .pasted
                    let windowGone = result == .notPasted(windowGone: true)
                    SoundFX.shared.play(.pasteDone, style: self.settings.soundEffectStyle, volume: self.settings.soundVolume)
                    // Edits of a translation or a rewritten letter say nothing about recognition
                    if mode.autoPaste, pastedViaAX, mode.llmMode.isEmpty || mode.llmMode == "clean",
                       self.settings.learnFromEdits ?? true,
                       let pid = capturedApp?.processIdentifier, capturedApp?.bundleIdentifier != Bundle.main.bundleIdentifier {
                        self.editLearner.watch(pasted: finalText, pid: pid, appName: appName)
                    }
                    let missed = mode.autoPaste && !pastedViaAX
                    // Without Accessibility nothing can be pasted; otherwise the window just did not come forward
                    let allowed = AppControl.access != .none
                    let appLeftOut = result == .appNotAllowed
                    if self.hudMustStay() {
                        if missed {
                            self.statusBannerMessage = windowGone
                                ? "Фразу збережено в Історії і в буфері. Вікно, куди вона мала вставитись, уже закрите."
                                : appLeftOut
                                ? "Фраза в буфері (⌘V). Шепоту не дозволено вставляти в цю програму."
                                : (allowed
                                    ? "Не вдалося повернутися у вікно, тому фраза в буфері (⌘V) і в Історії."
                                    : "Фраза в буфері (⌘V). Щоб вставлялася сама, дозвольте вставку в Налаштуваннях.")
                        }
                        return
                    }
                    if missed {
                        self.hud.showToast(
                            style: self.settings.recordingWindowStyle,
                            icon: "doc.on.clipboard.fill",
                            message: windowGone
                                ? "У буфері й в Історії. Вікно, куди фраза мала вставитись, уже закрите."
                                : appLeftOut ? "У буфері (⌘V) · Цю програму Шепоту не дозволено"
                                : (allowed ? "Не вдалося повернутися у вікно · текст у буфері (⌘V)" : "У буфері (⌘V) · Дозвольте вставку в Налаштуваннях"),
                            duration: 2.8,
                            tone: .neutral,
                            onTap: { [weak self] in
                                self?.onOpenMainWindowRequested?(windowGone || (allowed && !appLeftOut) ? .history : .configuration)
                            }
                        )
                    } else if let note = Self.offlineNote(for: resp) {
                        self.hud.showToast(
                            style: self.settings.recordingWindowStyle,
                            icon: "wifi.slash",
                            message: note,
                            duration: 1.9,
                            tone: .neutral
                        )
                    } else {
                        self.hud.showDone(style: self.settings.recordingWindowStyle)
                    }
                }

                // Compress & archive audio in background so UI never stalls
                let retention = self.settings.audioRetention
                let storageRef = self.storage
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let archivedFile = storageRef.archiveWAVToM4A(wavURL: wavURL, id: recID, retention: retention)
                    let item = RecordingItem(
                        id: recID,
                        timestamp: Date(),
                        durationMs: durationMs > 0 ? durationMs : resp.durationSec * 1000.0,
                        wordCount: words,
                        charCount: finalText.count,
                        processingMs: resp.processingMs,
                        appName: appName,
                        appBundleID: appBundle,
                        modeName: mode.name,
                        engineUsed: resp.engineUsed,
                        text: finalText,
                        rawText: resp.rawText,
                        audioFile: archivedFile,
                        noVoice: false,
                        fromFile: false,
                        groqAssisted: resp.groqAssisted,
                        netPending: resp.onlineCheckSkipped,
                        llmPending: resp.llmSkipped
                    )
                    storageRef.saveRecording(item)
                    DispatchQueue.main.async {
                        self?.reloadHistory()
                        self?.reloadStats()
                    }
                }

            case .failure(let err):
                // Preserve audio in history even if recognition failed, so user NEVER loses a recording!
                let recID = UUID().uuidString
                let savedFile = self.storage.archiveWAVToM4A(wavURL: wavURL, id: recID, retention: .oneWeek)
                let fallbackItem = RecordingItem(
                    id: recID,
                    timestamp: Date(),
                    durationMs: durationMs,
                    wordCount: 0,
                    charCount: 0,
                    processingMs: 0,
                    appName: appName,
                    appBundleID: appBundle,
                    modeName: mode.name,
                    engineUsed: RecordingItem.failedEngineLabel,
                    text: "[Не вдалося розпізнати — аудіо збережено, натисніть «Повторити» в Історії]",
                    rawText: "",
                    audioFile: savedFile,
                    noVoice: false,
                    fromFile: false,
                    groqAssisted: false
                )
                self.storage.saveRecording(fallbackItem)
                self.reloadHistory()
                if self.hudMustStay() {
                    self.statusBannerMessage = "Попередню фразу не вдалося розпізнати. Аудіо лежить в Історії."
                    return
                }
                self.hud.showToast(
                    style: self.settings.recordingWindowStyle,
                    icon: "exclamationmark.triangle.fill",
                    message: err.localizedDescription,
                    duration: 4.0,
                    tone: .error,
                    onTap: { [weak self] in
                        self?.hud.hide()
                        self?.onOpenMainWindowRequested?(.history)
                    }
                )
            }
        }
    }

    // MARK: - Hands-free auto-stop

    private var lastVoiceAt = Date()
    private static let silenceLimitSec: TimeInterval = 20
    /// Waveform level (0…1 after the recorder's boost) above which a slice counts as speech
    private static let voiceLevelThreshold: CGFloat = 0.2

    /// A forgotten hands-free recording stops itself after a long silence instead of running for an hour.
    private func trackSilence(levels: [CGFloat]) {
        guard case .recording(let handsFree) = sessionPhase, handsFree,
              settings.autoStopOnSilence ?? true else { return }
        if (levels.suffix(3).max() ?? 0) > Self.voiceLevelThreshold {
            lastVoiceAt = Date()
        } else if Date().timeIntervalSince(lastVoiceAt) > Self.silenceLimitSec {
            lastVoiceAt = Date()
            stopAndTranscribe()
        }
    }

    // MARK: - Catch-up after offline

    /// Records inserted without the online check or the AI step finish those steps once the network is back.
    /// Only History is updated — nothing is pasted again.
    func redoOfflineItems() {
        guard isOnline, sessionPhase == .idle, settings.autoRedoAfterOffline ?? true else { return }
        let cutoff = Date().addingTimeInterval(-48 * 3600)
        let pending = storage.fetchHistory(limit: 250)
            .filter { ($0.netPending || $0.llmPending) && !$0.noVoice && $0.timestamp > cutoff }
            .prefix(5)
        for item in pending {
            let audioExists = !item.audioFile.isEmpty
                && FileManager.default.fileExists(atPath: storage.resolveAudioURL(item.audioFile).path)
            if item.netPending && audioExists && workerStatus.hasGroqKey {
                retranscribeHistoryItem(item, engineChoice: .hybrid, silent: true)
            } else if item.llmPending {
                applyAIToHistoryItem(item, silent: true)
            }
        }
    }

    // MARK: - Learning vocabulary

    private static let learnedKey = "learnedCorrections"
    private static let dismissedKey = "dismissedCorrections"
    private static let suggestAfter = 3

    private func learnCorrections(_ corrections: [(from: String, to: String)]) {
        guard !corrections.isEmpty else { return }
        var counts = (UserDefaults.standard.dictionary(forKey: Self.learnedKey) as? [String: Int]) ?? [:]
        for c in corrections {
            counts["\(c.from.lowercased())\t\(c.to)", default: 0] += 1
        }
        UserDefaults.standard.set(counts, forKey: Self.learnedKey)
        refreshVocabSuggestions()
    }

    private static let editedKey = "userCorrections"
    /// A fix made by hand is a much stronger signal than a disagreement between two recognisers
    private static let suggestAfterEdits = 2

    private func learnFromUserEdits(_ corrections: [(from: String, to: String)]) {
        var counts = (UserDefaults.standard.dictionary(forKey: Self.editedKey) as? [String: Int]) ?? [:]
        var keys = Set<String>()
        for c in corrections {
            let key = "\(c.from.lowercased())\t\(c.to)"
            counts[key, default: 0] += 1
            keys.insert(key)
        }
        UserDefaults.standard.set(counts, forKey: Self.editedKey)
        let known = Set(vocabSuggestions.map(\.id))
        refreshVocabSuggestions()
        if let fresh = vocabSuggestions.first(where: { keys.contains($0.id) && !known.contains($0.id) }), sessionPhase == .idle {
            hud.showToast(
                style: settings.recordingWindowStyle,
                icon: "character.book.closed.fill",
                message: "У словник? «\(fresh.from)» → «\(fresh.to)»",
                duration: 3.5,
                tone: .success,
                onTap: { [weak self] in
                    self?.hud.hide()
                    self?.onOpenMainWindowRequested?(.vocabulary)
                }
            )
        }
    }

    func refreshVocabSuggestions() {
        let heard = (UserDefaults.standard.dictionary(forKey: Self.learnedKey) as? [String: Int]) ?? [:]
        let edited = (UserDefaults.standard.dictionary(forKey: Self.editedKey) as? [String: Int]) ?? [:]
        var counts = heard.filter { $0.value >= Self.suggestAfter }
        for (key, value) in edited where value >= Self.suggestAfterEdits {
            counts[key] = max(counts[key] ?? 0, value)
        }
        let dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? [])
        let existing = Set(settings.replacements.map { $0.from.lowercased() })
        vocabSuggestions = counts.compactMap { key, count -> VocabSuggestion? in
            let parts = key.components(separatedBy: "\t")
            guard parts.count == 2,
                  !dismissed.contains(key), !existing.contains(parts[0]) else { return nil }
            return VocabSuggestion(from: parts[0], to: parts[1], count: count)
        }
        .sorted { $0.count > $1.count }
    }

    func acceptVocabSuggestion(_ suggestion: VocabSuggestion) {
        settings.replacements.append(ReplacementRule(from: suggestion.from, to: suggestion.to))
        // Brand names also go to the dictionary, which the AI cleanup reads
        if suggestion.to.contains(where: { $0.isUppercase || $0.isASCII && $0.isLetter }),
           !settings.vocabulary.contains(where: { $0.caseInsensitiveCompare(suggestion.to) == .orderedSame }) {
            settings.vocabulary.append(suggestion.to)
        }
        refreshVocabSuggestions()
    }

    func dismissVocabSuggestion(_ suggestion: VocabSuggestion) {
        var dismissed = UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? []
        dismissed.append(suggestion.id)
        UserDefaults.standard.set(dismissed, forKey: Self.dismissedKey)
        refreshVocabSuggestions()
    }

    private func startLivePreviewTimer() {
        stopLivePreviewTimer()
        previewInFlight = false
        previewTimer = Timer.scheduledTimer(withTimeInterval: 1.35, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      case .recording = self.sessionPhase,
                      !self.previewInFlight,
                      let url = self.activeRecordingURL else { return }
                self.recorder.flushCurrentWAV()
                guard FileManager.default.fileExists(atPath: url.path) else { return }
                self.previewInFlight = true
                self.engine.requestPreview(audioURL: url) { [weak self] txt in
                    guard let self else { return }
                    self.previewInFlight = false
                    if case .recording = self.sessionPhase, !txt.isEmpty {
                        self.hud.updateLivePreview(txt)
                    }
                }
            }
        }
    }

    private func stopLivePreviewTimer() {
        previewTimer?.invalidate()
        previewTimer = nil
        previewInFlight = false
    }

    // MARK: - Mode Switching

    func cycleActiveMode() {
        guard !settings.modes.isEmpty else { return }
        let idx = settings.modes.firstIndex(where: { $0.id == settings.activeModeID }) ?? 0
        let next = settings.modes[(idx + 1) % settings.modes.count]
        settings.activeModeID = next.id
        hud.showToast(style: settings.recordingWindowStyle, icon: next.icon, message: "Режим: \(next.name)", isWarning: false, duration: 1.3)
        onMenuStateChanged?()
    }

    // MARK: - File Transcription & Re-transcribe

    func promptAndTranscribeFile() {
        let panel = NSOpenPanel()
        panel.title = "Виберіть аудіо або відео для розпізнавання"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .quickTimeMovie, .wav, .mp3]

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }

        transcribeExternalFile(url: fileURL)
    }

    func transcribeExternalFile(url: URL) {
        statusBannerMessage = "Розпізнаємо файл «\(url.lastPathComponent)»…"
        hud.showTranscribing(style: .mini, label: "Файл: \(url.lastPathComponent)…")
        let mode = settings.activeMode

        engine.transcribe(audioURL: url, mode: mode, settings: settings, isFile: true) { [weak self] result in
            guard let self else { return }
            self.hud.hide()
            switch result {
            case .success(let resp):
                let txt = resp.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !txt.isEmpty else {
                    self.statusBannerMessage = "У файлі не виявлено мовлення"
                    return
                }
                TextInserter.copyToClipboard(txt)
                let words = txt.split(whereSeparator: \.isWhitespace).count
                let item = RecordingItem(
                    id: UUID().uuidString,
                    timestamp: Date(),
                    durationMs: resp.durationSec * 1000.0,
                    wordCount: words,
                    charCount: txt.count,
                    processingMs: resp.processingMs,
                    appName: url.lastPathComponent,
                    appBundleID: "",
                    modeName: mode.name,
                    engineUsed: resp.engineUsed,
                    text: txt,
                    rawText: resp.rawText,
                    audioFile: url.path,
                    noVoice: false,
                    fromFile: true,
                    groqAssisted: resp.groqAssisted
                )
                self.storage.saveRecording(item)
                self.reloadHistory()
                self.reloadStats()
                self.selectedSection = .history
                self.statusBannerMessage = "Файл розпізнано (\(words) слів) і скопійовано в буфер!"
                self.onOpenMainWindowRequested?(.history)

            case .failure(let err):
                self.statusBannerMessage = "Помилка: \(err.localizedDescription)"
            }
        }
    }

    /// Mode the recording was made in (so a retry applies the same AI step), else the active one.
    private func modeForItem(_ item: RecordingItem) -> ShepitMode {
        settings.modes.first(where: { $0.name == item.modeName }) ?? settings.activeMode
    }

    static func offlineNote(for resp: TranscriptionResponse) -> String? {
        switch (resp.onlineCheckSkipped, resp.llmSkipped) {
        case (true, true): return "Вставлено без онлайн-перевірки й ШІ"
        case (false, true): return "Вставлено без ШІ-обробки"
        case (true, false): return "Вставлено без онлайн-перевірки"
        default: return nil
        }
    }

    /// Run a saved recording through another mode: clean-up when the mode asks for it, otherwise recognize again.
    func reprocessHistoryItem(_ item: RecordingItem, as mode: ShepitMode) {
        if mode.llmMode.isEmpty || item.noVoice || item.isFailedRecognition || item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let engine: EngineChoice = mode.engine == .groq ? .groq : .parakeet
            retranscribeHistoryItem(item, engineChoice: engine, silent: false, modeOverride: mode)
            return
        }
        statusBannerMessage = "Обробляємо «\(mode.name)»…"
        engine.postprocess(text: item.text, mode: mode, settings: settings) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let out):
                guard out.applied, !out.text.isEmpty else {
                    self.statusBannerMessage = "Зараз не вдалося обробити. Спробуйте ще раз, коли буде мережа."
                    return
                }
                var updated = item
                updated.text = out.text
                updated.wordCount = out.text.split(whereSeparator: \.isWhitespace).count
                updated.charCount = out.text.count
                updated.modeName = mode.name
                updated.llmPending = false
                self.storage.saveRecording(updated)
                self.reloadHistory()
                TextInserter.copyToClipboard(out.text)
                self.statusBannerMessage = "Текст у режимі «\(mode.name)» скопійовано."
            case .failure(let err):
                self.statusBannerMessage = "Помилка: \(err.localizedDescription)"
            }
        }
    }

    func retranscribeHistoryItem(_ item: RecordingItem, engineChoice: EngineChoice, silent: Bool = false, modeOverride: ShepitMode? = nil) {
        guard !item.audioFile.isEmpty else { return }
        let url = storage.resolveAudioURL(item.audioFile)
        guard FileManager.default.fileExists(atPath: url.path) else {
            if !silent { statusBannerMessage = "Аудіофайл для цього запису вже очищено" }
            return
        }
        if !silent {
            if let modeOverride {
                statusBannerMessage = "Обробляємо «\(modeOverride.name)»…"
            } else {
                statusBannerMessage = engineChoice == .parakeet
                    ? "Розпізнаємо ще раз локально…"
                    : "Перевіряємо онлайн через \(engineChoice.shortBadge)…"
            }
        }
        let mode = modeOverride ?? modeForItem(item)
        engine.transcribe(
            audioURL: url,
            mode: mode,
            settings: settings,
            forceEngine: engineChoice,
            isFile: true,
            forceNetwork: engineChoice != .parakeet
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let resp):
                guard !resp.text.isEmpty else {
                    if !silent { self.statusBannerMessage = "Мовлення не знайдено" }
                    return
                }
                var updated = item
                updated.text = resp.text
                updated.rawText = resp.rawText
                updated.wordCount = resp.text.split(whereSeparator: \.isWhitespace).count
                updated.charCount = resp.text.count
                updated.engineUsed = resp.engineUsed
                updated.modeName = mode.name
                updated.noVoice = false
                updated.groqAssisted = resp.groqAssisted
                updated.netPending = resp.onlineCheckSkipped
                updated.llmPending = resp.llmSkipped
                self.storage.saveRecording(updated)
                self.reloadHistory()
                self.reloadStats()
                guard !silent else { return }
                TextInserter.copyToClipboard(resp.text)
                if let note = Self.offlineNote(for: resp) {
                    self.statusBannerMessage = "Оновлено локально й скопійовано · \(note.lowercased())"
                } else {
                    self.statusBannerMessage = "Оновлено та скопійовано в буфер!"
                }
            case .failure(let err):
                if !silent { self.statusBannerMessage = "Помилка: \(err.localizedDescription)" }
            }
        }
    }

    /// History → «Обробити ШІ»: runs only the AI step the mode asked for over the saved text.
    func applyAIToHistoryItem(_ item: RecordingItem, silent: Bool = false) {
        let mode = modeForItem(item)
        guard !mode.llmMode.isEmpty, !item.text.isEmpty else { return }
        if !silent { statusBannerMessage = "Обробляємо ШІ («\(mode.name)»)…" }
        engine.postprocess(text: item.text, mode: mode, settings: settings) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let out):
                guard out.applied else {
                    if !silent { self.statusBannerMessage = "ШІ зараз недоступний — спробуйте пізніше" }
                    return
                }
                var updated = item
                updated.text = out.text
                updated.wordCount = out.text.split(whereSeparator: \.isWhitespace).count
                updated.charCount = out.text.count
                updated.llmPending = false
                self.storage.saveRecording(updated)
                self.reloadHistory()
                guard !silent else { return }
                TextInserter.copyToClipboard(out.text)
                self.statusBannerMessage = "Оброблено ШІ та скопійовано в буфер!"
            case .failure(let err):
                if !silent { self.statusBannerMessage = "Помилка: \(err.localizedDescription)" }
            }
        }
    }

    // MARK: - History & Audio Playback

    private static let historyLimit = 3000

    func reloadHistory() {
        let pendingID = uiPendingDeleteItem?.id
        if AppState.snapshotMode, !AppState.snapshotSamples.isEmpty {
            let query = historySearch.trimmingCharacters(in: .whitespacesAndNewlines)
            historyItems = AppState.snapshotSamples.filter { item in
                guard item.id != pendingID else { return false }
                guard !query.isEmpty else { return true }
                return item.text.localizedCaseInsensitiveContains(query)
                    || item.appName.localizedCaseInsensitiveContains(query)
                    || item.modeName.localizedCaseInsensitiveContains(query)
            }
            return
        }
        // Heavy days run to 150 phrases: 250 records were only about three days of them
        historyItems = storage.fetchHistory(search: historySearch, limit: Self.historyLimit).filter { $0.id != pendingID }
    }

    func reloadStats() {
        stats = storage.fetchStats(range: statRange, typingBaselineWPM: settings.typingBaselineWPM)
    }

    private var pendingDeleteWorkItem: DispatchWorkItem?

    /// Hides the record at once but really deletes it only after a grace period, so it can be restored.
    func deleteItem(_ item: RecordingItem) {
        if playingItemID == item.id {
            stopAudioPlayback()
        }
        commitPendingDelete()
        uiPendingDeleteItem = item
        reloadHistory()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.uiPendingDeleteItem?.id == item.id else { return }
                self.commitPendingDelete()
            }
        }
        pendingDeleteWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    func undoDelete() {
        pendingDeleteWorkItem?.cancel()
        uiPendingDeleteItem = nil
        reloadHistory()
    }

    func commitPendingDelete() {
        pendingDeleteWorkItem?.cancel()
        guard let item = uiPendingDeleteItem else { return }
        uiPendingDeleteItem = nil
        storage.deleteHistoryItem(item)
        reloadHistory()
        reloadStats()
    }

    func togglePlayAudio(for item: RecordingItem) {
        if playingItemID == item.id {
            stopAudioPlayback()
            return
        }
        stopAudioPlayback()
        guard !item.audioFile.isEmpty else { return }
        let url = storage.resolveAudioURL(item.audioFile)
        guard FileManager.default.fileExists(atPath: url.path) else {
            statusBannerMessage = "Аудіофайл уже видалено за правилом зберігання"
            return
        }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.play()
            audioPlayer = p
            playingItemID = item.id
        } catch {
            statusBannerMessage = "Не вдалося відтворити аудіо"
        }
    }

    func stopAudioPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        playingItemID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playingItemID = nil
            self.audioPlayer = nil
        }
    }

    // MARK: - 1-Click Local Model Installer & API Key Setup (for clean Macs)

    func saveAPIKey(name: String, rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let keysDir = home.appendingPathComponent(".config/keys", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: keysDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let fileURL = keysDir.appendingPathComponent("\(name).key")
            try (trimmed + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

            if name == "groq" {
                uiGroqKeyInput = ""
                uiShowGroqKeyEditor = false
                workerStatus.hasGroqKey = true
            } else if name == "gemini" {
                uiGeminiKeyInput = ""
                uiShowGeminiKeyEditor = false
                workerStatus.hasGeminiKey = true
            }
            engine.refreshStatus()
            statusBannerMessage = "Ключ \(name.uppercased()) збережено в ~/.config/keys/\(name).key"
        } catch {
            statusBannerMessage = "Не вдалося зберегти ключ: \(error.localizedDescription)"
        }
    }

    func installLocalParakeetModel() {
        guard !isInstallingModel else { return }
        isInstallingModel = true
        modelInstallProgress = 0.04
        modelInstallStage = "Крок 1/3 · Підготовка середовища Apple MLX…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let pyBin = home.appendingPathComponent(".local/share/uv/tools/parakeet-mlx/bin/python").path

            if !FileManager.default.isExecutableFile(atPath: pyBin) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                let cmd = """
                set -e
                export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
                if ! command -v uv >/dev/null 2>&1; then
                  curl -LsSf https://astral.sh/uv/install.sh | sh
                fi
                export PATH="$HOME/.local/bin:$PATH"
                uv tool install parakeet-mlx --python 3.12 --force
                """
                proc.arguments = ["-c", cmd]
                let errPipe = Pipe()
                proc.standardError = errPipe
                proc.standardOutput = Pipe()
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus != 0 {
                        let errTxt = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        Task { @MainActor in
                            self?.isInstallingModel = false
                            self?.modelInstallStage = ""
                            self?.statusBannerMessage = "Помилка встановлення parakeet-mlx: \(errTxt.prefix(140))"
                        }
                        return
                    }
                } catch {
                    Task { @MainActor in
                        self?.isInstallingModel = false
                        self?.modelInstallStage = ""
                        self?.statusBannerMessage = "Помилка запуску інсталятора: \(error.localizedDescription)"
                    }
                    return
                }
            }

            let modelsRoot = home.appendingPathComponent(".local/share/models", isDirectory: true)
            let modelDir = modelsRoot.appendingPathComponent("parakeet-ultra-mlx-fp16", isDirectory: true)
            let stageDir = modelsRoot.appendingPathComponent(".parakeet-ultra-staging", isDirectory: true)
            let configDest = modelDir.appendingPathComponent("config.json")
            let weightsDest = modelDir.appendingPathComponent("model.safetensors")

            let existingSize = (try? FileManager.default.attributesOfItem(atPath: weightsDest.path)[.size] as? Int64) ?? 0
            let existingConfig = (try? Data(contentsOf: configDest)) ?? Data()
            if ModelPackage.weightsAreComplete(byteCount: existingSize), ModelPackage.configIsUsable(existingConfig) {
                Task { @MainActor in
                    self?.finishModelInstallation()
                }
                return
            }

            try? FileManager.default.removeItem(at: stageDir)
            try? FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let stageConfig = stageDir.appendingPathComponent("config.json")
            let stageVocab = stageDir.appendingPathComponent("vocab.txt")
            let stageWeights = stageDir.appendingPathComponent("model.safetensors")

            let failInstall = { (message: String) in
                try? FileManager.default.removeItem(at: stageDir)
                Task { @MainActor in
                    self?.downloadProgressObs?.invalidate()
                    self?.downloadProgressObs = nil
                    self?.isInstallingModel = false
                    self?.modelInstallStage = ""
                    self?.statusBannerMessage = message
                }
            }

            Task { @MainActor in
                self?.modelInstallProgress = 0.16
                self?.modelInstallStage = "Крок 2/3 · Завантаження конфігурації моделі…"
            }

            guard let cfgURL = URL(string: "https://huggingface.co/beshkenadze/parakeet-ultra-mlx-fp16/resolve/main/config.json"),
                  let vocabURL = URL(string: "https://huggingface.co/beshkenadze/parakeet-ultra-mlx-fp16/resolve/main/vocab.txt"),
                  let weightsURL = URL(string: "https://huggingface.co/beshkenadze/parakeet-ultra-mlx-fp16/resolve/main/model.safetensors") else {
                failInstall("Помилка адреси моделі.")
                return
            }

            do {
                let cfgStatus = try Self.downloadFile(from: cfgURL, to: stageConfig)
                let cfgData = (try? Data(contentsOf: stageConfig)) ?? Data()
                guard cfgStatus == 200, ModelPackage.configIsUsable(cfgData) else {
                    failInstall("Конфігурацію моделі не вдалося завантажити (код \(cfgStatus)). Робоча модель лишилась на місці.")
                    return
                }
                let vocabStatus = try Self.downloadFile(from: vocabURL, to: stageVocab)
                let vocabSize = (try? FileManager.default.attributesOfItem(atPath: stageVocab.path)[.size] as? Int64) ?? 0
                guard vocabStatus == 200, vocabSize > 100 else {
                    failInstall("Словник моделі не вдалося завантажити (код \(vocabStatus)). Робоча модель лишилась на місці.")
                    return
                }
            } catch {
                failInstall("Помилка завантаження моделі: \(error.localizedDescription). Робоча модель лишилась на місці.")
                return
            }

            Task { @MainActor in
                guard let self else { return }
                self.modelInstallProgress = 0.18
                self.modelInstallStage = "Крок 2/3 · Завантаження Parakeet Ultra (0%)…"

                let task = URLSession.shared.downloadTask(with: weightsURL) { [weak self] tempURL, response, err in
                    guard let self else { return }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if let err {
                        try? FileManager.default.removeItem(at: stageDir)
                        Task { @MainActor in
                            self.downloadProgressObs?.invalidate()
                            self.downloadProgressObs = nil
                            self.isInstallingModel = false
                            self.modelInstallStage = ""
                            self.statusBannerMessage = "Помилка завантаження моделі: \(err.localizedDescription). Робоча модель лишилась на місці."
                        }
                        return
                    }
                    guard let tempURL, status == 200 else {
                        try? FileManager.default.removeItem(at: stageDir)
                        Task { @MainActor in
                            self.downloadProgressObs?.invalidate()
                            self.downloadProgressObs = nil
                            self.isInstallingModel = false
                            self.modelInstallStage = ""
                            self.statusBannerMessage = "Модель не завантажилась (код \(status)). Робоча модель лишилась на місці."
                        }
                        return
                    }
                    do {
                        try? FileManager.default.removeItem(at: stageWeights)
                        try FileManager.default.copyItem(at: tempURL, to: stageWeights)
                        let size = (try? FileManager.default.attributesOfItem(atPath: stageWeights.path)[.size] as? Int64) ?? 0
                        guard ModelPackage.weightsAreComplete(byteCount: size) else {
                            try? FileManager.default.removeItem(at: stageDir)
                            throw NSError(domain: "ShepitModel", code: -1, userInfo: [NSLocalizedDescriptionKey: "файл закороткий"])
                        }
                        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
                        try Self.replaceFile(stageConfig, at: configDest)
                        try Self.replaceFile(stageVocab, at: modelDir.appendingPathComponent("vocab.txt"))
                        try Self.replaceFile(stageWeights, at: weightsDest)
                        try? FileManager.default.removeItem(at: stageDir)
                        Task { @MainActor in
                            self.finishModelInstallation()
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: stageDir)
                        Task { @MainActor in
                            self.downloadProgressObs?.invalidate()
                            self.downloadProgressObs = nil
                            self.isInstallingModel = false
                            self.modelInstallStage = ""
                            self.statusBannerMessage = "Помилка збереження моделі: \(error.localizedDescription). Робоча модель лишилась на місці."
                        }
                    }
                }

                self.downloadProgressObs = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] prog, _ in
                    let frac = max(0.0, min(1.0, prog.fractionCompleted))
                    let gb = Double(prog.completedUnitCount) / 1_073_741_824.0
                    Task { @MainActor in
                        guard let self else { return }
                        self.modelInstallProgress = 0.18 + frac * 0.76
                        self.modelInstallStage = String(format: "Крок 2/3 · Завантаження моделі: %.0f%% (%.2f / 1.3 ГБ)…", frac * 100.0, gb)
                    }
                }

                self.activeDownloadTask = task
                task.resume()
            }
        }
    }

    /// Downloads into `dest` and returns the HTTP status. A failed status does not touch the live model folder.
    nonisolated private static func downloadFile(from url: URL, to dest: URL) throws -> Int {
        let sem = DispatchSemaphore(value: 0)
        var status = 0
        var failure: Error?
        let task = URLSession.shared.downloadTask(with: url) { temp, response, err in
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let err {
                failure = err
            } else if let temp {
                do {
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.copyItem(at: temp, to: dest)
                } catch {
                    failure = error
                }
            } else {
                failure = NSError(domain: "ShepitModel", code: -2, userInfo: [NSLocalizedDescriptionKey: "порожня відповідь"])
            }
            sem.signal()
        }
        task.resume()
        sem.wait()
        if let failure { throw failure }
        return status
    }

    nonisolated private static func replaceFile(_ source: URL, at dest: URL) throws {
        if FileManager.default.fileExists(atPath: dest.path) {
            _ = try FileManager.default.replaceItemAt(dest, withItemAt: source)
        } else {
            try FileManager.default.moveItem(at: source, to: dest)
        }
    }

    private func finishModelInstallation() {
        downloadProgressObs?.invalidate()
        downloadProgressObs = nil
        activeDownloadTask = nil
        modelInstallProgress = 0.96
        modelInstallStage = "Крок 3/3 · Запуск Parakeet Ultra на Apple GPU…"
        engine.restartWorker()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self else { return }
            self.isInstallingModel = false
            self.modelInstallProgress = 1.0
            self.modelInstallStage = ""
            self.statusBannerMessage = "Модель Parakeet Ultra встановлено й завантажено в пам'ять."
        }
    }

    // MARK: - Quick Pastes & History Export

    var recentPastes: [RecordingItem] {
        Array(historyItems.filter { !$0.noVoice && !$0.text.isEmpty }.prefix(5))
    }

    func copyRecentItem(_ item: RecordingItem) {
        TextInserter.copyToClipboard(item.text)
        hud.showToast(
            style: settings.recordingWindowStyle,
            icon: "doc.on.doc.fill",
            message: "Скопійовано в буфер обміну",
            isWarning: false,
            duration: 1.3
        )
    }

    func exportHistory(format: String) -> URL? {
        let items = historyItems.filter { !$0.noVoice && !$0.text.isEmpty }
        guard !items.isEmpty else {
            statusBannerMessage = "Історія порожня для експорту"
            return nil
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm"
        let timestamp = dateFormatter.string(from: Date())
        let tempDir = home.appendingPathComponent("Downloads", isDirectory: true)

        let outURL: URL
        let content: String

        switch format.lowercased() {
        case "markdown", "md":
            outURL = tempDir.appendingPathComponent("Шепіт_Історія_\(timestamp).md")
            var md = "# Історія диктування «Шепіт»\n\n*Експортовано: \(Date().formatted()) · Записів: \(items.count)*\n\n---\n\n"
            for item in items {
                md += "### \(item.timestamp.formatted()) · \(item.appName.isEmpty ? "Застосунок" : item.appName) (\(item.wordCount) слів)\n"
                md += "> Режим: \(item.modeName) · Движок: \(item.engineUsed)\n\n"
                md += "\(item.text)\n\n---\n\n"
            }
            content = md

        case "srt":
            outURL = tempDir.appendingPathComponent("Шепіт_Субтитри_\(timestamp).srt")
            var srt = ""
            var currentSec: Double = 0
            for (idx, item) in items.reversed().enumerated() {
                let start = currentSec
                let dur = max(1.5, item.durationMs / 1000.0)
                let end = start + dur
                currentSec = end + 0.5

                func srtTime(_ sec: Double) -> String {
                    let totalMs = Int(sec * 1000)
                    let h = totalMs / 3600000
                    let m = (totalMs % 3600000) / 60000
                    let s = (totalMs % 60000) / 1000
                    let ms = totalMs % 1000
                    return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
                }

                srt += "\(idx + 1)\n"
                srt += "\(srtTime(start)) --> \(srtTime(end))\n"
                // A blank line ends a subtitle, so a paragraph break inside one becomes a plain line break
                srt += "\(item.text.replacingOccurrences(of: "\n\n", with: "\n"))\n\n"
            }
            content = srt

        default: // txt
            outURL = tempDir.appendingPathComponent("Шепіт_Історія_\(timestamp).txt")
            var txt = "ІСТОРІЯ ДИКТУВАННЯ «ШЕПІТ» (\(items.count) записів)\n\n"
            for item in items {
                txt += "[\(item.timestamp.formatted()) | \(item.appName)]\n\(item.text)\n\n"
            }
            content = txt
        }

        do {
            try content.write(to: outURL, atomically: true, encoding: .utf8)
            statusBannerMessage = "Експортовано у Завантаження: \(outURL.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([outURL])
            return outURL
        } catch {
            statusBannerMessage = "Помилка експорту: \(error.localizedDescription)"
            return nil
        }
    }
}
