# Shepit

Native voice dictation for **macOS on Apple Silicon** (`M1`–`M4`). Hold the right `Option (⌥)`, speak naturally, and about a quarter of a second later the text is pasted into the active field of your chat, editor or notes.

**[Project page and live demo →](https://slavashootit.github.io/shepit/)** · **[Download `.dmg` (Apple Silicon) →](https://github.com/slavashootit/shepit/releases/latest)** · [Українською](README.md)

> The app interface is in Ukrainian. Recognition works for 25 languages, English included.

---

## Quick install (15 seconds)

One command in Terminal installs `/Applications/Шепіт.app`, clears the Gatekeeper quarantine and opens the app:

```bash
curl -fsSL https://slavashootit.github.io/shepit/install.sh | zsh
```

Or download **[`Shepit-AppleSilicon.dmg`](https://github.com/slavashootit/shepit/releases/latest/download/Shepit-AppleSilicon.dmg)** and drag the app into `Applications`.

After the first launch:
1. On the home screen, allow the **microphone** and **pasting**. Without the second one the text stays on the clipboard.
   - macOS 27.3 and later: click “+”, pick Шепіт, choose Override System Protections (not Choose Apps) and confirm the warnings. They are strict because an app with this permission can control the whole Mac. Shepit needs it to hear the recording key and to paste the text.
   - Older versions: switch Шепіт on in the list.
2. Open the **Models** tab and click the button to install **Parakeet Ultra (~1.3 GB)**. The app sets up Apple MLX and downloads the offline model.

---

## Why Shepit

- **Instant offline recognition on the Apple GPU (`Parakeet Ultra` via MLX, with `Parakeet v3` as a fallback):** the model loads the moment you start speaking and frees its memory (~1.3 GB) after 3 idle minutes. A phrase is recognized in ~`0.25 s` with no internet and no subscription.
- **Smart brand-name backup (`Groq Whisper Large v3`):** with a free Groq key, hybrid mode re-checks only the phrases where the local model was unsure of a word or heard a foreign product name.
- **Two ways to use the right `Option (⌥)`:**
  - **Hold (push-to-talk):** hold `Option` to record, release to paste.
  - **Short tap (`< 280 ms`):** hands-free recording for longer thoughts; tap again to finish, `Esc` to cancel.
- **Doesn't go deaf after sleep:** every recording opens a fresh `AVAudioEngine` session on the live `AudioDeviceID` (survives laptop sleep, AirPods switching and external USB mics), and the global `CGEventTap` recovers by itself after system timeouts.
- **AI modes, dictionary and history:**
  - **Voice to text**, **Clean thought** (removes filler words and slips) and **Translate to English** (`⌥⇧K`), with modes bound to specific apps.
  - Custom term dictionary and instant replacements.
  - Full local stats (words, WPM, time saved, activity by app) and searchable history in SQLite (`~/Library/Application Support/Shepit/`); replay a recording or re-transcribe any audio file by dropping it into the window.

---

## Build from source

Apple Silicon Mac (`macOS 14 Sonoma` or later) with `Xcode Command Line Tools` (`xcode-select --install`):

```bash
git clone https://github.com/slavashootit/shepit.git
cd shepit
./build.sh
open "/Applications/Шепіт.app"
```

The binary is compiled directly with `swiftc`, has no third-party Swift dependencies and weighs ~1.5 MB.

---

## License

[MIT License](LICENSE)
