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
        RuleCheck.expect(ModelPackage.configIsUsable(Data("{\"model\":1}".utf8)), "a real config file is accepted")
        RuleCheck.expect(!ModelPackage.configIsUsable(Data("not json".utf8)), "an error page is not a config")
        RuleCheck.expect(!ModelPackage.weightsAreComplete(byteCount: 1000), "a short download is not a model")
        RuleCheck.expect(ModelPackage.weightsAreComplete(byteCount: ModelPackage.minWeightBytes + 1), "a full weight file is a model")

        if RuleCheck.failures.isEmpty {
            print("ok")
        } else {
            for name in RuleCheck.failures { print("FAIL \(name)") }
            exit(1)
        }
    }
}
