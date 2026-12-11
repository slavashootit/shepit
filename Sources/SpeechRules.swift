import Foundation

/// Decisions that must not depend on a live microphone, so tests can pin them down.
enum SpeechRules {
    /// Shorter than this, the key press was a brush and the audio is thrown away.
    static let minimumHoldMs = 220.0

    static func shouldKeepPhrase(heldMs: Double) -> Bool {
        heldMs >= minimumHoldMs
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

enum ModelPackage {
    static let minWeightBytes: Int64 = 1_100_000_000

    static func configIsUsable(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], !obj.isEmpty else {
            return false
        }
        return true
    }

    static func weightsAreComplete(byteCount: Int64) -> Bool {
        byteCount > minWeightBytes
    }
}
