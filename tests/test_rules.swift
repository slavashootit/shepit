import Foundation

enum RuleCheck {
    static var failures: [String] = []

    static func expect(_ condition: Bool, _ name: String) {
        if !condition { failures.append(name) }
    }
}

@main
struct RuleTests {
    static func main() {
        RuleCheck.expect(!SpeechRules.shouldKeepPhrase(heldMs: 100), "a short tap is thrown away")
        RuleCheck.expect(SpeechRules.shouldKeepPhrase(heldMs: 400), "a real hold is kept")
        // The file is 280 ms longer than the hold because of the tail. That must not save a brush.
        RuleCheck.expect(!SpeechRules.shouldKeepPhrase(heldMs: 100), "tail does not count toward the hold")
        RuleCheck.expect(
            SpeechRules.isQuietAccidental(heldMs: 400, peak: 0.02),
            "a quiet half-second is still an accidental blip"
        )
        RuleCheck.expect(
            !SpeechRules.isQuietAccidental(heldMs: 1500, peak: 0.02),
            "a long quiet hold is not judged by the file's extra tail"
        )
        RuleCheck.expect(
            !SpeechRules.isQuietAccidental(heldMs: 400, peak: 0.2),
            "a loud short phrase is speech"
        )

        RuleCheck.expect(
            PasteRules.route(hasTarget: true, targetAlive: true, targetIsUs: false) == .activateThenPaste,
            "a phrase returns to the window it was spoken in"
        )
        RuleCheck.expect(
            PasteRules.route(hasTarget: true, targetAlive: false, targetIsUs: false) == .clipboardOnly,
            "a closed window does not receive the phrase in whatever is now in front"
        )
        RuleCheck.expect(
            PasteRules.route(hasTarget: false, targetAlive: false, targetIsUs: false) == .pasteIntoFront,
            "with no captured window the phrase goes to the front app"
        )
        RuleCheck.expect(
            !PasteRules.shouldRestoreClipboard(insertsStillWaiting: 1),
            "the old clipboard waits until the last queued phrase lands"
        )
        RuleCheck.expect(
            PasteRules.shouldRestoreClipboard(insertsStillWaiting: 0),
            "the old clipboard comes back after the last phrase"
        )
        RuleCheck.expect(
            !WorkerTiming.timedOut(runningMs: 1000, limitMs: 22000),
            "time spent waiting in line is not a timeout"
        )
        RuleCheck.expect(
            WorkerTiming.timedOut(runningMs: 22000, limitMs: 22000),
            "a job that itself runs too long does time out"
        )

        if RuleCheck.failures.isEmpty {
            print("ok")
        } else {
            for name in RuleCheck.failures { print("FAIL \(name)") }
            exit(1)
        }
    }
}
