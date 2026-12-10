import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import CoreMedia

final class AudioRecorder {
    private var session: AVCaptureSession?
    private var captureSink: CaptureSink?
    private let captureQueue = DispatchQueue(label: "ua.slava.shepit.capture", qos: .userInteractive)
    private var pendingLevelSamples: [Int16] = []
    private let sampleLock = NSLock()
    private var recordedSamples16k: [Int16] = []
    private var isCapturing = false
    private var startTime: Date?
    private var currentWAVURL: URL?
    private var flushTimer: DispatchSourceTimer?
    private var watchdogWorkItem: DispatchWorkItem?
    private var recoveryAttempts = 0
    private var configRestarts = 0
    private var activeUID = ""
    private var configObserver: NSObjectProtocol?

    var onWaveformUpdate: (([CGFloat], TimeInterval) -> Void)?
    var onDevicesChanged: (() -> Void)?
    /// true — the microphone has delivered nothing but digital zeros (or nothing at all) for a few seconds
    var onMicSilence: ((Bool) -> Void)?
    private var lastSignalAt = Date()
    private var silenceReported = false
    private var silenceTimer: Timer?
    private static let silenceAlarmSec: TimeInterval = 3.0

    private var rollingBands: [CGFloat] = Array(repeating: 0.08, count: 28)
    /// About 0.45 s kept in memory before the key goes down, so the first syllable is not cut.
    private var preRoll: [Int16] = []
    private let preRollMax = 16_000 * 45 / 100
    private var keepWarm = false

    init() {
        registerDeviceListeners()
    }

    // MARK: - Device Enumeration

    static func listInputDevices() -> [AudioInputDevice] {
        var defaultID = AudioDeviceID(0)
        var defSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defAddr, 0, nil, &defSize, &defaultID)

        var propSize: UInt32 = 0
        var devsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devsAddr, 0, nil, &propSize) == noErr,
              propSize > 0 else { return [] }

        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devsAddr, 0, nil, &propSize, &ids) == noErr else {
            return []
        }

        var result: [AudioInputDevice] = []
        for devID in ids {
            guard inputChannelCount(for: devID) > 0 else { continue }
            let name = deviceStringProperty(devID, selector: kAudioObjectPropertyName) ?? "Мікрофон \(devID)"
            let uid = deviceStringProperty(devID, selector: kAudioDevicePropertyDeviceUID) ?? "\(devID)"
            // Skip aggregate virtual taps created internally by macOS if unnamed
            if name.hasPrefix("CADefaultDeviceAggregate") { continue }
            result.append(AudioInputDevice(id: devID, uid: uid, name: name, isDefault: devID == defaultID))
        }

        result.sort { a, b in
            if a.isDefault != b.isDefault { return a.isDefault }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return result
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, rawPtr) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func deviceStringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfStr) == noErr,
              let unwrapped = cfStr?.takeUnretainedValue() else { return nil }
        return unwrapped as String
    }

    /// The device a recording will actually use: the preferred one if connected, else system default.
    static func resolveInputDevice(preferredUID: String) -> AudioDeviceID {
        let devices = listInputDevices()
        if !preferredUID.isEmpty, let m = devices.first(where: { $0.uid == preferredUID }) { return m.id }
        return devices.first(where: { $0.isDefault })?.id ?? 0
    }

    private static func transportType(_ deviceID: AudioDeviceID) -> UInt32 {
        guard deviceID != 0 else { return 0 }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value)
        return value
    }

    static func isBluetooth(_ deviceID: AudioDeviceID) -> Bool {
        let t = transportType(deviceID)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    static func builtInMicUID() -> String? {
        listInputDevices().first(where: { transportType($0.id) == kAudioDeviceTransportTypeBuiltIn })?.uid
    }

    // MARK: - Diagnostics log (~/Library/Application Support/Shepit/audio.log)

    private static let logQueue = DispatchQueue(label: "ua.slava.shepit.audiolog")
    private static let logStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func log(_ message: String) {
        let line = "\(logStamp.string(from: Date())) \(message)\n"
        logQueue.async {
            guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Shepit", isDirectory: true) else { return }
            let url = dir.appendingPathComponent("audio.log")
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 300_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    private func registerDeviceListeners() {
        let sysObj = AudioObjectID(kAudioObjectSystemObject)
        var devsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(sysObj, &devsAddr, DispatchQueue.main) { [weak self] _, _ in
            self?.onDevicesChanged?()
        }
        AudioObjectAddPropertyListenerBlock(sysObj, &defAddr, DispatchQueue.main) { [weak self] _, _ in
            self?.onDevicesChanged?()
        }
    }

    // MARK: - Permission Check

    static func checkMicrophonePermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default:
            completion(false)
        }
    }

    // MARK: - Recording Lifecycle
    //
    // Capture goes through AVCaptureSession, not AVAudioEngine: the engine's input node reports
    // the *default* device's format even after another device is selected (tap never fires, or the
    // app crashes on restart) — exactly what happens with Bluetooth headphones connected.
    // AVCaptureSession opens the chosen device directly and hands us 16 kHz mono PCM16.

    /// Keeps the microphone open and remembers only the last fraction of a second. Nothing is written until a recording starts.
    func warm(preferredUID: String) {
        keepWarm = true
        guard !isCapturing else { return }
        if session?.isRunning == true, activeUID == preferredUID { return }
        activeUID = preferredUID
        do { try setupAndStartEngine(preferredUID: preferredUID) }
        catch { Self.log("warm mic failed: \(error.localizedDescription)") }
    }

    func startRecording(preferredUID: String) throws -> URL {
        let sameDevice = session?.isRunning == true && activeUID == preferredUID
        if !sameDevice {
            stopEngineInstance()
            try setupAndStartEngine(preferredUID: preferredUID)
        }

        sampleLock.lock()
        recordedSamples16k = preRoll
        recordedSamples16k.reserveCapacity(16_000 * 60)
        preRoll.removeAll(keepingCapacity: true)
        sampleLock.unlock()

        rollingBands = Array(repeating: 0.08, count: 28)
        recoveryAttempts = 0
        configRestarts = 0
        activeUID = preferredUID
        isCapturing = true
        startTime = Date()

        let tempDir = FileManager.default.temporaryDirectory
        let url = tempDir.appendingPathComponent("shepit_live_\(UUID().uuidString).wav")
        currentWAVURL = url

        try setupAndStartEngine(preferredUID: preferredUID)

        // Periodic flush to disk every 900 ms so realtime preview worker can read live audio
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.9, repeating: 0.9)
        timer.setEventHandler { [weak self] in
            self?.flushCurrentWAV()
        }
        timer.resume()
        flushTimer = timer

        scheduleWatchdog()
        startSilenceMonitor()
        return url
    }

    /// The watchdog above only checks the first moments; headsets can also drop out in the middle.
    private func startSilenceMonitor() {
        silenceTimer?.invalidate()
        sampleLock.lock(); lastSignalAt = Date().addingTimeInterval(1.5); sampleLock.unlock()
        silenceReported = false
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.isCapturing else { return }
            self.sampleLock.lock()
            let quietFor = Date().timeIntervalSince(self.lastSignalAt)
            self.sampleLock.unlock()
            let silent = quietFor > Self.silenceAlarmSec
            guard silent != self.silenceReported else { return }
            self.silenceReported = silent
            self.onMicSilence?(silent)
            if silent {
                Self.log("mic silent for \(Int(quietFor)) s mid-recording → reopening input")
                do { try self.setupAndStartEngine(preferredUID: self.activeUID) }
                catch { Self.log("reopen after silence failed: \(error.localizedDescription)") }
            } else {
                Self.log("mic signal is back")
            }
        }
    }

    /// Anti-zombie watchdog. A USB mic that hangs after sleep is detected in 0.8 s.
    /// Bluetooth headsets need 1–3 s to switch into headset mode and start with silence,
    /// so they get a longer grace period and silence alone is not treated as a failure.
    private func scheduleWatchdog() {
        watchdogWorkItem?.cancel()
        let bluetooth = Self.isBluetooth(Self.resolveInputDevice(preferredUID: activeUID))
        let wd = DispatchWorkItem { [weak self] in
            guard let self, self.isCapturing, self.recoveryAttempts < 3 else { return }
            self.sampleLock.lock()
            let count = self.recordedSamples16k.count
            let nonZero = self.recordedSamples16k.prefix(4000).contains { $0 != 0 }
            self.sampleLock.unlock()

            guard count < 100 || (!bluetooth && !nonZero) else { return }
            self.recoveryAttempts += 1
            // 1st retry: same device again (BT) or system default (USB zombie);
            // 2nd: system default; 3rd: built-in mic as the last resort.
            let nextUID: String
            switch self.recoveryAttempts {
            case 1: nextUID = bluetooth ? self.activeUID : ""
            case 2: nextUID = ""
            default: nextUID = Self.builtInMicUID() ?? ""
            }
            Self.log("watchdog: samples=\(count) nonZero=\(nonZero) bt=\(bluetooth) → retry #\(self.recoveryAttempts) uid='\(nextUID)'")
            self.activeUID = nextUID
            do { try self.setupAndStartEngine(preferredUID: nextUID) }
            catch { Self.log("watchdog retry failed: \(error.localizedDescription)") }
            self.scheduleWatchdog()
        }
        watchdogWorkItem = wd
        DispatchQueue.main.asyncAfter(deadline: .now() + (bluetooth ? 2.5 : 0.8), execute: wd)
    }

    private func setupAndStartEngine(preferredUID: String) throws {
        stopEngineInstance()

        let unavailable = NSError(domain: "ShepitAudio", code: -1, userInfo: [NSLocalizedDescriptionKey: "Мікрофон тимчасово недоступний"])

        var device: AVCaptureDevice?
        if !preferredUID.isEmpty {
            device = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
            ).devices.first(where: { $0.uniqueID == preferredUID })
        }
        if device == nil { device = AVCaptureDevice.default(for: .audio) }
        guard let device else { throw unavailable }

        let newSession = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        guard newSession.canAddInput(input) else { throw unavailable }
        newSession.addInput(input)

        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let sink = CaptureSink { [weak self] samples in self?.processSamples(samples) }
        output.setSampleBufferDelegate(sink, queue: captureQueue)
        guard newSession.canAddOutput(output) else { throw unavailable }
        newSession.addOutput(output)

        newSession.startRunning()
        guard newSession.isRunning else { throw unavailable }
        session = newSession
        captureSink = sink
        Self.log("capture started device='\(device.localizedName)' uid='\(device.uniqueID)'")

        configObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: newSession, queue: .main
        ) { [weak self] note in
            guard let self, self.isCapturing, self.session === newSession, self.configRestarts < 3 else { return }
            self.configRestarts += 1
            let reason = (note.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? "?"
            Self.log("capture runtime error (\(reason)) → restart #\(self.configRestarts)")
            do { try self.setupAndStartEngine(preferredUID: self.activeUID) }
            catch { Self.log("restart after runtime error failed: \(error.localizedDescription)") }
        }
    }

    func stopRecording() -> (wavURL: URL?, durationMs: Double) {
        isCapturing = false
        silenceTimer?.invalidate()
        silenceTimer = nil
        watchdogWorkItem?.cancel()
        watchdogWorkItem = nil
        flushTimer?.cancel()
        flushTimer = nil
        // Leave the microphone open so the next phrase still has a little audio from before the key.

        let elapsedMs: Double
        if let st = startTime {
            elapsedMs = Date().timeIntervalSince(st) * 1000.0
        } else {
            elapsedMs = 0
        }

        sampleLock.lock()
        let sampleCount = recordedSamples16k.count
        sampleLock.unlock()
        Self.log("stop: \(Int(elapsedMs)) ms, samples=\(sampleCount)")

        // The microphone never delivered audio — there is no file to transcribe.
        guard sampleCount > 0 else {
            currentWAVURL = nil
            return (nil, elapsedMs)
        }

        flushCurrentWAV()
        return (currentWAVURL, elapsedMs)
    }

    func cancelRecording() {
        isCapturing = false
        silenceTimer?.invalidate()
        silenceTimer = nil
        watchdogWorkItem?.cancel()
        watchdogWorkItem = nil
        flushTimer?.cancel()
        flushTimer = nil
        sampleLock.lock()
        recordedSamples16k.removeAll(keepingCapacity: true)
        sampleLock.unlock()

        if let url = currentWAVURL {
            try? FileManager.default.removeItem(at: url)
        }
        currentWAVURL = nil
        sampleLock.lock()
        recordedSamples16k.removeAll()
        sampleLock.unlock()
    }

    private func stopEngineOnly() {
        watchdogWorkItem?.cancel()
        flushTimer?.cancel()
        stopEngineInstance()
    }

    private func stopEngineInstance() {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
            configObserver = nil
        }
        if let s = session {
            s.stopRunning()
            session = nil
        }
        captureSink = nil
        pendingLevelSamples.removeAll(keepingCapacity: true)
    }

    // MARK: - Incoming 16 kHz mono PCM16 & Waveform (capture queue)

    private func processSamples(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        let capturing = isCapturing

        sampleLock.lock()
        if capturing {
            recordedSamples16k.append(contentsOf: samples)
            if samples.contains(where: { $0 > 1 || $0 < -1 }) { lastSignalAt = Date() }
        } else if keepWarm {
            preRoll.append(contentsOf: samples)
            if preRoll.count > preRollMax {
                preRoll.removeFirst(preRoll.count - preRollMax)
            }
        }
        sampleLock.unlock()
        guard capturing else { return }

        // Buffers arrive in small chunks of varying size; emit one waveform bar per ~21 ms
        // so the HUD moves at the same pace on every microphone.
        pendingLevelSamples.append(contentsOf: samples)
        guard pendingLevelSamples.count >= 340 else { return }
        var sumSq: Float = 0
        for v in pendingLevelSamples {
            let f = Float(v) / 32768.0
            sumSq += f * f
        }
        let rms = sqrt(sumSq / Float(pendingLevelSamples.count))
        pendingLevelSamples.removeAll(keepingCapacity: true)
        // Non-linear perceptual boost so normal conversational voice moves smoothly
        let normalizedLevel = CGFloat(min(1.0, max(0.06, pow(Double(rms) * 8.5, 0.62))))

        let elapsed = startTime.map { Date().timeIntervalSince($0) } ?? 0
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCapturing else { return }
            self.rollingBands.removeFirst()
            self.rollingBands.append(normalizedLevel)
            self.onWaveformUpdate?(self.rollingBands, elapsed)
        }
    }

    func flushCurrentWAV() {
        guard let url = currentWAVURL else { return }
        sampleLock.lock()
        let snapshot = recordedSamples16k
        sampleLock.unlock()
        guard !snapshot.isEmpty else { return }

        let dataBytes = snapshot.count * 2
        var wav = Data(capacity: 44 + dataBytes)
        func putASCII(_ s: String) { wav.append(contentsOf: s.utf8) }
        func putU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func putU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        putASCII("RIFF")
        putU32(UInt32(36 + dataBytes))
        putASCII("WAVE")
        putASCII("fmt ")
        putU32(16)
        putU16(1) // PCM
        putU16(1) // Mono
        putU32(16000)
        putU32(32000)
        putU16(2)
        putU16(16)
        putASCII("data")
        putU32(UInt32(dataBytes))

        snapshot.withUnsafeBytes { ptr in
            wav.append(contentsOf: ptr)
        }
        try? wav.write(to: url, options: .atomic)
    }
}

/// Receives sample buffers from AVCaptureAudioDataOutput and forwards raw PCM16 samples.
private final class CaptureSink: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let handler: ([Int16]) -> Void
    init(handler: @escaping ([Int16]) -> Void) { self.handler = handler }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length >= 2 else { return }
        var samples = [Int16](repeating: 0, count: length / 2)
        let status = samples.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: (length / 2) * 2, destination: raw.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return }
        handler(samples)
    }
}
