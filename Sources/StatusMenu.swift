import SwiftUI
import AppKit

/// The menu-bar card: record, the current mode and microphone in words, the last two phrases.
struct StatusMenuView: View {
    @ObservedObject var app: AppState
    @ObservedObject var updater: Updater
    var close: () -> Void = {}
    var relayout: () -> Void = {}
    @Environment(\.colorScheme) private var scheme

    private var desk: DeskPalette { DeskPalette(scheme: scheme) }
    private var link: Color {
        scheme == .dark
            ? Color(red: 0.894, green: 0.694, blue: 0.353)
            : Color(red: 0.541, green: 0.353, blue: 0.071)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ShepitMark(color: desk.voice)
                Text("Шепіт")
                    .font(.system(size: 15, weight: .semibold))
            }
            recordButton
                .padding(.top, 12)
            Button("Розпізнати файл…") {
                close()
                app.promptAndTranscribeFile()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundColor(desk.muted)
            .padding(.top, 8)

            pickerRow(
                title: "Режим",
                value: app.settings.activeMode.name,
                open: app.statusMenuFocus == "mode"
            ) {
                app.statusMenuFocus = app.statusMenuFocus == "mode" ? "" : "mode"
            }
            if app.statusMenuFocus == "mode" {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(app.settings.modes) { mode in
                        choice(mode.name, on: mode.id == app.settings.activeModeID) {
                            app.settings.activeModeID = mode.id
                            app.statusMenuFocus = ""
                        }
                    }
                }
                .padding(.bottom, 4)
            }

            pickerRow(
                title: "Мікрофон",
                value: app.currentMicrophoneDisplayName,
                open: app.statusMenuFocus == "mic"
            ) {
                app.statusMenuFocus = app.statusMenuFocus == "mic" ? "" : "mic"
            }
            if app.statusMenuFocus == "mic" {
                VStack(alignment: .leading, spacing: 2) {
                    choice("Системний типовий", on: app.settings.selectedMicUID.isEmpty) {
                        app.settings.selectedMicUID = ""
                        app.statusMenuFocus = ""
                    }
                    ForEach(app.inputDevices) { dev in
                        choice(dev.isDefault ? "\(dev.name) (типовий)" : dev.name, on: app.settings.selectedMicUID == dev.uid) {
                            app.settings.selectedMicUID = dev.uid
                            app.statusMenuFocus = ""
                        }
                    }
                }
                .padding(.bottom, 4)
            }

            if !app.recentPastes.isEmpty {
                Text("Останнє")
                    .font(.system(size: 12))
                    .foregroundColor(desk.muted)
                    .padding(.top, 14)
                ForEach(Array(app.recentPastes.prefix(2))) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(preview(item.text))
                            .font(.system(size: 13))
                            .foregroundColor(desk.fg)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Копія") {
                            TextInserter.copyToClipboard(item.text)
                            close()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(link)
                    }
                    .padding(.top, 8)
                }
            }

            if updater.available != nil || updater.phase == .checking {
                Button(updateTitle) {
                    if updater.available != nil { updater.install() } else { Task { await updater.check() } }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(link)
                .padding(.top, 12)
            }

            Rectangle().fill(desk.line).frame(height: 1).padding(.top, 14)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    linkButton("Історія") { open(.history) }
                    linkButton("Словник") { open(.vocabulary) }
                    linkButton("Налаштування") { open(.configuration) }
                }
                HStack(spacing: 14) {
                    linkButton("Звук") { open(.sound) }
                    linkButton("Режими") { open(.modes) }
                    linkButton("Моделі") { open(.models) }
                    Spacer(minLength: 0)
                    linkButton("Вийти") { NSApp.terminate(nil) }
                }
            }
            .padding(.top, 10)
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .background(desk.bg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(desk.line, lineWidth: 1)
        )
        .onChange(of: app.statusMenuFocus) { _, _ in relayout() }
        .onChange(of: app.sessionPhase) { _, _ in relayout() }
    }

    private var recordButton: some View {
        Button(action: record) {
            Text(recordTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(scheme == .dark ? Color(red: 0.024, green: 0.157, blue: 0.110) : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(Capsule().fill(desk.voice))
        }
        .buttonStyle(.plain)
    }

    private var recordTitle: String {
        switch app.sessionPhase {
        case .idle: return "Почати запис"
        case .recording: return "Зупинити запис"
        case .transcribing: return "Розпізнавання…"
        }
    }

    private var updateTitle: String {
        if case .installing(let text) = updater.phase { return text }
        if let release = updater.available { return "Оновити до \(release.version)" }
        if updater.phase == .checking { return "Перевіряю оновлення…" }
        return "Перевірити оновлення"
    }

    private func record() {
        close()
        if case .transcribing = app.sessionPhase {
            app.hud.showToast(
                style: app.settings.recordingWindowStyle == .none ? .classic : app.settings.recordingWindowStyle,
                icon: "ellipsis",
                message: "Попередня фраза ще обробляється",
                duration: 1.8
            )
            return
        }
        app.toggleRecordingFromMenuOrButton()
    }

    private func open(_ section: AppSection) {
        close()
        app.selectedSection = section
        app.onOpenMainWindowRequested?(nil)
    }

    private func pickerRow(title: String, value: String, open: Bool, toggle: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(desk.muted)
                Text(value)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(desk.fg)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(open ? "сховати" : "змінити", action: toggle)
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(link)
        }
        .padding(.top, 14)
    }

    private func choice(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if on {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(desk.voice)
                    }
                }
                .frame(width: 12, height: 12)
                Text(title)
                    .font(.system(size: 13, weight: on ? .semibold : .regular))
                    .foregroundColor(desk.fg)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(desk.fg)
    }

    private func preview(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        if clean.count <= 64 { return clean }
        return String(clean.prefix(64)) + "…"
    }
}

struct ShepitMark: View {
    var color: Color
    var body: some View {
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(Array([0.42, 1.0, 1.0, 1.0, 0.42].enumerated()), id: \.offset) { _, share in
                Capsule().fill(color).frame(width: 2, height: 12 * CGFloat(share))
            }
        }
        .frame(width: 16, height: 14)
    }
}
