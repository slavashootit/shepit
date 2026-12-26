import Foundation
import AppKit
import ApplicationServices

enum TextInserter {
    struct ActiveContext {
        var selectedText: String = ""
        var surroundingText: String = ""
        var appName: String = ""
        var appBundleID: String = ""
    }

    static func captureActiveContext(targetApp: NSRunningApplication?) -> ActiveContext {
        guard AXIsProcessTrusted() else {
            return ActiveContext(
                selectedText: "",
                surroundingText: "",
                appName: targetApp?.localizedName ?? "",
                appBundleID: targetApp?.bundleIdentifier ?? ""
            )
        }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedElementObj: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedElementObj)
        guard err == .success, let focusedElement = focusedElementObj else {
            return ActiveContext(
                selectedText: "",
                surroundingText: "",
                appName: targetApp?.localizedName ?? "",
                appBundleID: targetApp?.bundleIdentifier ?? ""
            )
        }
        let elem = focusedElement as! AXUIElement
        var selText = ""
        var valText = ""

        var selObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXSelectedTextAttribute as CFString, &selObj) == .success,
           let str = selObj as? String {
            selText = str.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var valObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valObj) == .success,
           let str = valObj as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count > 600 {
                valText = String(trimmed.suffix(600))
            } else {
                valText = trimmed
            }
        }

        return ActiveContext(
            selectedText: selText,
            surroundingText: valText,
            appName: targetApp?.localizedName ?? "",
            appBundleID: targetApp?.bundleIdentifier ?? ""
        )
    }

    static func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    enum InsertResult: Equatable {
        /// The phrase was pasted, or the mode only asked to copy it.
        case pasted
        /// Left on the clipboard. `windowGone` means the original window had already closed.
        case notPasted(windowGone: Bool)
        /// Left on the clipboard: the permission covers only chosen apps, and this one is not among them.
        case appNotAllowed
    }

    private struct InsertJob {
        var text: String
        var autoPaste: Bool
        var restore: Bool
        var target: NSRunningApplication?
        var window: AXUIElement?
        var completion: (InsertResult) -> Void
    }

    private static var jobs: [InsertJob] = []
    private static var busy = false
    /// The clipboard as it was before this burst of phrases. Never a previous phrase.
    private static var savedOriginal: [[NSPasteboard.PasteboardType: Data]]?
    private static var restoreWork: DispatchWorkItem?
    private static var ourChangeCount = -1

    // MARK: - Returning to the window the phrase was spoken in

    static func focusedWindow(of app: NSRunningApplication) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let window = value, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return (window as! AXUIElement)
    }

    private static func windowClosed(_ window: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role) == .invalidUIElement
    }

    private static func isInFront(_ job: InsertJob) -> Bool {
        guard let target = job.target,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else { return false }
        // Apps that do not report their windows can only be matched by application
        guard let wanted = job.window, let current = focusedWindow(of: target) else { return true }
        return CFEqual(wanted, current)
    }

    private static func bringForward(_ job: InsertJob) {
        guard let target = job.target else { return }
        target.activate()
        // activate() alone may be refused to a background app; Accessibility is not
        let element = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.3)
        AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let window = job.window {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Sends ⌘V only once the right window really is in front; gives up after about a second.
    private static func pasteWhenInFront(job: InsertJob, expectedChangeCount: Int, attemptsLeft: Int) {
        if isInFront(job) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                pasteKeystroke(job: job, expectedChangeCount: expectedChangeCount)
            }
        } else if attemptsLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                pasteWhenInFront(job: job, expectedChangeCount: expectedChangeCount, attemptsLeft: attemptsLeft - 1)
            }
        } else {
            finish(job, .notPasted(windowGone: false), expectedChangeCount: expectedChangeCount)
        }
    }

    /// Pastes `text` into the window that was in front when the phrase was spoken.
    /// Phrases wait in line, so one phrase is never saved as the "original" clipboard of the next.
    static func insertText(
        _ text: String,
        autoPaste: Bool,
        restorePreviousClipboard: Bool,
        targetApp: NSRunningApplication?,
        targetWindow: AXUIElement? = nil,
        completion: @escaping (InsertResult) -> Void
    ) {
        let deliver: (InsertResult) -> Void = { result in
            if Thread.isMainThread {
                completion(result)
            } else {
                DispatchQueue.main.async { completion(result) }
            }
        }
        guard !text.isEmpty else {
            deliver(.notPasted(windowGone: false))
            return
        }
        let job = InsertJob(
            text: text,
            autoPaste: autoPaste,
            restore: restorePreviousClipboard,
            target: targetApp,
            window: targetWindow,
            completion: deliver
        )
        let enqueue = {
            jobs.append(job)
            pumpInserts()
        }
        if Thread.isMainThread { enqueue() } else { DispatchQueue.main.async(execute: enqueue) }
    }

    private static func pumpInserts() {
        guard !busy, !jobs.isEmpty else { return }
        restoreWork?.cancel()
        restoreWork = nil
        busy = true
        let job = jobs.removeFirst()
        let pb = NSPasteboard.general
        // The user copied something in between: that is the clipboard to keep, not the older one
        if pb.changeCount != ourChangeCount { savedOriginal = nil }
        // With a limited permission a paste can vanish without an error: the phrase stays on the clipboard
        let access = AppControl.access
        let chainWantsRestore = access == .allApps && (job.restore || jobs.contains { $0.restore })
        if chainWantsRestore, savedOriginal == nil {
            savedOriginal = snapshotClipboard(pb)
        }
        pb.clearContents()
        pb.setString(job.text, forType: .string)
        let expectedChangeCount = pb.changeCount
        ourChangeCount = expectedChangeCount

        guard job.autoPaste else {
            finish(job, .pasted, expectedChangeCount: expectedChangeCount)
            return
        }
        guard access != .none else {
            finish(job, .notPasted(windowGone: false), expectedChangeCount: expectedChangeCount)
            return
        }
        let receiver = job.target ?? NSWorkspace.shared.frontmostApplication
        guard access == .allApps || AppControl.reaches(receiver?.bundleIdentifier) else {
            finish(job, .appNotAllowed, expectedChangeCount: expectedChangeCount)
            return
        }

        let ownBundle = Bundle.main.bundleIdentifier
        let alive = (job.target.map { !$0.isTerminated } ?? false) && !(job.window.map(windowClosed) ?? false)
        let targetIsUs = job.target?.bundleIdentifier != nil && job.target?.bundleIdentifier == ownBundle
        let route = PasteRules.route(hasTarget: job.target != nil, targetAlive: alive, targetIsUs: targetIsUs)
        switch route {
        case .clipboardOnly:
            finish(job, .notPasted(windowGone: true), expectedChangeCount: expectedChangeCount)
        case .activateThenPaste:
            // Already there: leave focus alone, so a floating input panel keeps it
            if !isInFront(job) { bringForward(job) }
            pasteWhenInFront(job: job, expectedChangeCount: expectedChangeCount, attemptsLeft: 16)
        case .pasteIntoFront:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                pasteKeystroke(job: job, expectedChangeCount: expectedChangeCount)
            }
        }
    }

    private static func pasteKeystroke(job: InsertJob, expectedChangeCount: Int) {
        guard let src = CGEventSource(stateID: .combinedSessionState),
              let keyDown = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false) else {
            finish(job, .notPasted(windowGone: false), expectedChangeCount: expectedChangeCount)
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
            keyUp.post(tap: .cgAnnotatedSessionEventTap)
            finish(job, .pasted, expectedChangeCount: expectedChangeCount)
        }
    }

    private static func finish(_ job: InsertJob, _ result: InsertResult, expectedChangeCount: Int) {
        // A phrase that was not pasted lives on the clipboard: never overwrite it with the old content
        if result != .pasted || !job.autoPaste { savedOriginal = nil }
        job.completion(result)
        busy = false
        if jobs.isEmpty {
            scheduleClipboardRestore(expectedChangeCount: expectedChangeCount)
        } else {
            pumpInserts()
        }
    }

    private static func scheduleClipboardRestore(expectedChangeCount: Int) {
        guard PasteRules.shouldRestoreClipboard(insertsStillWaiting: jobs.count),
              let saved = savedOriginal, !saved.isEmpty else {
            if jobs.isEmpty { savedOriginal = nil }
            return
        }
        let pb = NSPasteboard.general
        let work = DispatchWorkItem {
            guard jobs.isEmpty, !busy else { return }
            guard pb.changeCount == expectedChangeCount else { savedOriginal = nil; return }
            pb.clearContents()
            var restored: [NSPasteboardItem] = []
            for dict in saved {
                let item = NSPasteboardItem()
                for (type, data) in dict { item.setData(data, forType: type) }
                restored.append(item)
            }
            pb.writeObjects(restored)
            savedOriginal = nil
        }
        restoreWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    private static func snapshotClipboard(_ pb: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        var saved: [[NSPasteboard.PasteboardType: Data]] = []
        for item in pb.pasteboardItems ?? [] {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { dict[type] = data }
            }
            if !dict.isEmpty { saved.append(dict) }
        }
        return saved
    }
}
