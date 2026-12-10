import Foundation
import AppKit
import ApplicationServices

/// Watches the field a dictation was just pasted into and notices which words the author fixes by hand.
/// Only the changed word pairs leave this class: field contents are never stored or logged.
final class EditLearner {
    var onCorrections: (([(from: String, to: String)]) -> Void)?

    private let queue = DispatchQueue(label: "ua.slava.shepit.editlearner", qos: .utility)
    private var session: Session?
    private var timer: DispatchSourceTimer?

    private struct Session {
        let element: AXUIElement
        let pasted: String
        let prefix: String
        let suffix: String
        let appName: String
        /// The pasted stretch as it looked the last time it could still be found
        var latest: String
        var ticks = 0
    }

    private static let watchSeconds = 90
    private static let anchorLength = 40

    /// Call right after pasting `text` into the app with this process id.
    func watch(pasted text: String, pid: pid_t, appName: String) {
        queue.async { [weak self] in
            self?.finishNow()
            Self.enableAccessibilityTree(pid: pid)
            // Give the target app a moment to insert the text (and Electron apps to build their tree)
            self?.queue.asyncAfter(deadline: .now() + 0.7) { self?.begin(pasted: text, pid: pid, appName: appName) }
        }
    }

    /// A new dictation starts: take one last look and report what changed.
    func finish() {
        queue.async { [weak self] in
            guard let self, self.session != nil else { return }
            self.poll()
            self.finishNow()
        }
    }

    // MARK: - Session (all on `queue`)

    private func begin(pasted: String, pid: pid_t, appName: String, retried: Bool = false) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let obj = focused, CFGetTypeID(obj) == AXUIElementGetTypeID() else {
            // Electron apps need a moment the first time they are asked
            if !retried {
                queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.begin(pasted: pasted, pid: pid, appName: appName, retried: true)
                }
                return
            }
            AudioRecorder.log("edits: \(appName) — no focused field")
            return
        }
        let element = obj as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.3)

        // Never look into password fields
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        if (subrole as? String) == (kAXSecureTextFieldSubrole as String) { return }

        let needle = Self.flatten(pasted)
        guard needle.count >= 3, let value = Self.value(of: element),
              let found = value.range(of: needle, options: .backwards) else {
            AudioRecorder.log("edits: \(appName) — field text not readable")
            return
        }
        let prefix = String(value[..<found.lowerBound].suffix(Self.anchorLength))
        let suffix = String(value[found.upperBound...].prefix(Self.anchorLength))
        session = Session(element: element, pasted: needle, prefix: prefix, suffix: suffix, appName: appName, latest: needle)
        AudioRecorder.log("edits: watching \(appName)")

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }

    private func poll() {
        guard var s = session else { return }
        s.ticks += 1
        // The window closed, or the message was sent and the field emptied: keep what was seen last
        guard let value = Self.value(of: s.element), !value.isEmpty else {
            finishNow()
            return
        }
        if let region = Self.region(in: value, prefix: s.prefix, suffix: s.suffix),
           region.count >= s.pasted.count / 2, region.count <= s.pasted.count * 2 + 200 {
            s.latest = region
        }
        session = s
        if s.ticks >= Self.watchSeconds { finishNow() }
    }

    private func finishNow() {
        timer?.cancel()
        timer = nil
        guard let s = session else { return }
        session = nil
        let found = Self.corrections(from: s.pasted, to: s.latest)
        guard !found.isEmpty else { return }
        AudioRecorder.log("edits: \(s.appName) — \(found.count) word(s) fixed by hand")
        DispatchQueue.main.async { [weak self] in self?.onCorrections?(found) }
    }

    // MARK: - Reading the field

    /// Chromium and Electron apps (Claude, Slack, VS Code) expose their text only when asked to.
    private static func enableAccessibilityTree(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private static func value(of element: AXUIElement) -> String? {
        var obj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &obj) == .success,
              let text = obj as? String, text.count < 60_000 else { return nil }
        return flatten(text)
    }

    /// Rich editors report line breaks and spaces their own way; compare words, not whitespace.
    static func flatten(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{200B}" || $0 == "\u{FEFF}" }).joined(separator: " ")
    }

    static func region(in value: String, prefix: String, suffix: String) -> String? {
        var start = value.startIndex
        if !prefix.isEmpty {
            guard let p = value.range(of: prefix) else { return nil }
            start = p.upperBound
        }
        var end = value.endIndex
        if !suffix.isEmpty {
            guard let q = value.range(of: suffix, range: start..<value.endIndex) else { return nil }
            end = q.lowerBound
        }
        return String(value[start..<end])
    }

    // MARK: - What counts as a correction

    private static let punctuation = CharacterSet(charactersIn: ".,!?…:;«»\"“”„()[]{}—–-")

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { String($0).trimmingCharacters(in: punctuation) }
            .filter { !$0.isEmpty }
    }

    /// Word pairs where one to three pasted words were replaced by something that sounds like them.
    static func corrections(from before: String, to after: String) -> [(from: String, to: String)] {
        let a = words(before), b = words(after)
        guard !a.isEmpty, !b.isEmpty, a.count <= 900, b.count <= 1200 else { return [] }

        // Longest common subsequence: the unchanged words frame every edit
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }

        var result: [(from: String, to: String)] = []
        var removed: [String] = [], added: [String] = []

        func flush() {
            defer { removed.removeAll(); added.removeAll() }
            guard !removed.isEmpty, !added.isEmpty else { return }
            // Neighbouring words stay one phrase: «клод код» → «Claude Code» must not turn every «код» into «Code»
            if removed.count <= 3, added.count <= 3 {
                let old = removed.joined(separator: " "), new = added.joined(separator: " ")
                if isCorrection(old, new) { result.append((old, new)) }
            }
        }

        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                flush()
                i += 1; j += 1
            } else if j >= b.count || (i < a.count && table[i + 1][j] >= table[i][j + 1]) {
                removed.append(a[i]); i += 1
            } else {
                added.append(b[j]); j += 1
            }
        }
        flush()
        return Array(result.prefix(8))
    }

    static func isCorrection(_ old: String, _ new: String) -> Bool {
        guard old.count >= 3, new.count >= 2, old != new else { return false }
        // Only the case changed: worth learning for names like GitHub, noise at the start of a sentence
        if old.lowercased() == new.lowercased() { return new.dropFirst().contains(where: \.isUppercase) }
        let x = latin(old), y = latin(new)
        return max(similarity(x, y), similarity(skeleton(x), skeleton(y))) >= 0.55
    }

    private static let translit: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "h", "ґ": "g", "д": "d", "е": "e", "є": "ie", "ж": "zh", "з": "z",
        "и": "y", "і": "i", "ї": "i", "й": "i", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p",
        "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh",
        "щ": "sch", "ь": "", "ю": "iu", "я": "ia", "ы": "y", "э": "e", "ё": "io", "ъ": "",
        "'": "", "’": "", "ʼ": "", " ": "", "-": ""
    ]

    private static func latin(_ text: String) -> String {
        text.lowercased().map { translit[$0] ?? String($0) }.joined()
    }

    /// Consonant outline: vowels differ wildly between what is heard and how a brand is spelled.
    private static func skeleton(_ text: String) -> String {
        var out = ""
        for ch in text.replacingOccurrences(of: "ph", with: "f") {
            let c: Character
            switch ch {
            case "a", "e", "i", "o", "u", "y": continue
            case "c", "q": c = "k"
            case "g": c = "h"
            case "w": c = "v"
            default: c = ch
            }
            if out.last != c { out.append(c) }
        }
        return out
    }

    private static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...y.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, diagonal + (x[i - 1] == y[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count))
    }
}
