import Foundation

/// Decisions that must not depend on a live microphone, so tests can pin them down.
enum SpeechRules {
    /// Shorter than this, the key press was a brush and the audio is thrown away.
    static let minimumHoldMs = 220.0

    static func shouldKeepPhrase(heldMs: Double) -> Bool {
        heldMs >= minimumHoldMs
    }

    /// A quiet clip is an accidental tap only when the KEY was down for under a second.
    /// The saved file is longer: it also holds the short tail after the key goes up.
    static func isQuietAccidental(heldMs: Double, peak: Double) -> Bool {
        heldMs < 1000 && peak < 0.06
    }
}

enum PasteRoute: Equatable {
    /// Bring the app where the phrase was spoken back to the front, then paste.
    case activateThenPaste
    /// No particular window was captured. Paste into whatever is in front.
    case pasteIntoFront
    /// The captured window is gone. Leave the text on the clipboard.
    case clipboardOnly
}

enum PasteRules {
    static func route(hasTarget: Bool, targetAlive: Bool, targetIsUs: Bool) -> PasteRoute {
        guard hasTarget else { return .pasteIntoFront }
        if targetIsUs { return .pasteIntoFront }
        if !targetAlive { return .clipboardOnly }
        return .activateThenPaste
    }

    /// The user's old clipboard is put back only after the last queued phrase has landed.
    static func shouldRestoreClipboard(insertsStillWaiting: Int) -> Bool {
        insertsStillWaiting == 0
    }
}

enum WorkerTiming {
    /// The clock for "this took too long" starts when the worker begins the job,
    /// not while the job is still standing in line behind another phrase.
    static func timedOut(runningMs: Double, limitMs: Double) -> Bool {
        runningMs >= limitMs
    }
}
