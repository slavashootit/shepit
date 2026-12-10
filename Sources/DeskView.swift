import SwiftUI
import AppKit

/// Warm paper for the light theme, warm ink for the dark one. Mint stays the voice, darker on paper so it can be read.
struct DeskPalette {
    var dark: Bool

    init(scheme: ColorScheme) { dark = scheme == .dark }

    var bg: Color { dark ? Color(red: 0.078, green: 0.071, blue: 0.055) : Color(red: 0.957, green: 0.937, blue: 0.902) }
    var rail: Color { dark ? Color(red: 0.063, green: 0.055, blue: 0.043) : Color(red: 0.922, green: 0.894, blue: 0.839) }
    var fg: Color { dark ? Color(red: 0.957, green: 0.933, blue: 0.902) : Color(red: 0.110, green: 0.098, blue: 0.078) }
    var muted: Color { dark ? Color(red: 0.639, green: 0.596, blue: 0.525) : Color(red: 0.455, green: 0.420, blue: 0.369) }
    var voice: Color { dark ? Theme.accent : Color(red: 0.047, green: 0.420, blue: 0.302) }
    var line: Color { fg.opacity(0.12) }
}

/// The daily window: one phrase large, the days of recordings as a spine.
struct DeskView: View {
    @ObservedObject var app: AppState
    @Environment(\.colorScheme) private var scheme

    private var desk: DeskPalette { DeskPalette(scheme: scheme) }

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.dateFormat = "EE"
        return f
    }()

    var body: some View {
        HStack(spacing: 0) {
            rail
            sheet
        }
        .background(desk.bg)
        .onChange(of: app.historySearch) { _, _ in app.deskDayKey = "" }
        .onDrop(of: [.fileURL], isTargeted: $app.uiIsDropTargeted) { providers in
            guard let first = providers.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    Task { @MainActor in app.transcribeExternalFile(url: url) }
                }
            }
            return true
        }
        .overlay {
            if app.uiIsDropTargeted {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(desk.voice, style: StrokeStyle(lineWidth: 1.5, dash: [7]))
                    .background(desk.voice.opacity(0.06))
                    .padding(16)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { undoToast }
    }

    // MARK: Rail

    private var rail: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(days) { day in
                    let on = day.key == activeKey
                    Button {
                        app.deskDayKey = day.key
                        if app.selectedSection == .history { app.historySearch = "" }
                    } label: {
                        VStack(spacing: 1) {
                            Text(dayNumber(day.start))
                                .font(.system(size: 16, weight: .semibold))
                                .monospacedDigit()
                            Text(weekday(day.start))
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(on ? desk.fg : desk.muted)
                        .frame(width: 48, height: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(on ? desk.bg : Color.clear)
                        )
                        .overlay(alignment: .leading) {
                            if on {
                                Capsule().fill(desk.voice).frame(width: 2, height: 28)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dayAccessibility(day))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.top, 16)
            .padding(.bottom, 16)
        }
        .frame(width: 76)
        .background(desk.rail)
        .overlay(alignment: .trailing) { Rectangle().fill(desk.line).frame(width: 1) }
    }

    // MARK: Sheet

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let note = permissionNote {
                permissionLine(note)
            }
            if let item = featured {
                Text(timeFormatter.string(from: item.timestamp))
                    .font(.system(size: 13))
                    .foregroundColor(desk.muted)
                    .padding(.top, app.selectedSection == .history ? 18 : 28)
                Text(phrase(item))
                    .font(.system(size: 30, weight: .medium))
                    .foregroundColor(item.noVoice ? desk.muted : desk.fg)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.top, 14)
                HStack(spacing: 14) {
                    if !item.appName.isEmpty {
                        Text(item.appName).foregroundColor(desk.muted)
                    }
                    Text(item.modeName).foregroundColor(desk.voice)
                }
                .font(.system(size: 13))
                .padding(.top, 14)
                actions(for: item)
                    .padding(.top, 16)
            } else {
                emptySheet
            }
            Spacer(minLength: 16)
            earlierLines
        }
        .padding(.horizontal, 40)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            if app.selectedSection == .history {
                HStack(spacing: 8) {
                    Text("Пошук")
                        .foregroundColor(desk.muted)
                    TextField("", text: $app.historySearch)
                        .textFieldStyle(.plain)
                        .foregroundColor(desk.fg)
                }
                .font(.system(size: 15))
                .padding(.bottom, 8)
                .overlay(alignment: .bottom) { Rectangle().fill(desk.line).frame(height: 1) }
            } else {
                Spacer()
                Button("Знайти") { app.selectedSection = .history }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundColor(desk.muted)
            }
        }
        .frame(height: app.selectedSection == .history ? 36 : 22)
    }

    private func permissionLine(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note)
                .font(.system(size: 13))
                .foregroundColor(desk.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                if !app.hasMicPermission {
                    Button("Дозволити мікрофон") { app.requestMicPermission() }
                        .buttonStyle(.plain)
                        .foregroundColor(desk.fg)
                        .font(.system(size: 13, weight: .semibold))
                }
                if !app.hasAccessibilityPermission {
                    Button("Дозволити вставку") { app.requestAccessibility() }
                        .buttonStyle(.plain)
                        .foregroundColor(desk.fg)
                        .font(.system(size: 13, weight: .semibold))
                }
            }
        }
        .padding(.top, 18)
    }

    private var emptySheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(app.historySearch.isEmpty ? "Тут буде остання фраза." : "Нічого не знайдено за «\(app.historySearch)».")
                .font(.system(size: 28, weight: .medium))
                .foregroundColor(desk.fg)
            Text(app.historySearch.isEmpty
                 ? "Затисніть правий ⌥ і проговоріть. Або перетягніть сюди аудіо чи відео."
                 : "Спробуйте інше слово.")
                .font(.system(size: 14))
                .foregroundColor(desk.muted)
        }
        .padding(.top, 36)
        .frame(maxWidth: 560, alignment: .leading)
    }

    private var earlierLines: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !earlier.isEmpty {
                Rectangle().fill(desk.line).frame(height: 1).padding(.bottom, 6)
                ForEach(earlier) { item in
                    Button {
                        TextInserter.copyToClipboard(phrase(item))
                        app.uiCopiedItemID = item.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            if app.uiCopiedItemID == item.id { app.uiCopiedItemID = nil }
                        }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(timeFormatter.string(from: item.timestamp))
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                                .foregroundColor(desk.fg)
                            Text(phrase(item))
                                .font(.system(size: 13.5))
                                .foregroundColor(desk.muted)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Скопіювати цю фразу")
                }
            }
        }
    }

    private func actions(for item: RecordingItem) -> some View {
        let copied = app.uiCopiedItemID == item.id
        let playing = app.playingItemID == item.id
        let hasAudio = !item.audioFile.isEmpty && FileManager.default.fileExists(atPath: app.storage.resolveAudioURL(item.audioFile).path)
        return HStack(spacing: 18) {
            if hasAudio {
                Button(playing ? "Зупинити" : "Прослухати") { app.togglePlayAudio(for: item) }
                    .buttonStyle(.plain)
            }
            Button(copied ? "Скопійовано" : "Копіювати") {
                TextInserter.copyToClipboard(phrase(item))
                app.uiCopiedItemID = item.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if app.uiCopiedItemID == item.id { app.uiCopiedItemID = nil }
                }
            }
            .buttonStyle(.plain)
            Menu {
                ForEach(app.settings.modes.filter { $0.name != item.modeName }) { mode in
                    Button(mode.name) { app.reprocessHistoryItem(item, as: mode) }
                }
            } label: {
                Text("Інший режим")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Button("Видалити") { app.deleteItem(item) }
                .buttonStyle(.plain)
                .foregroundColor(desk.muted)
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundColor(desk.fg)
    }

    private var undoToast: some View {
        Group {
            if app.uiPendingDeleteItem != nil {
                HStack(spacing: 12) {
                    Text("Запис прибрано")
                        .font(.system(size: 13, weight: .semibold))
                    Button("Повернути") { app.undoDelete() }
                        .buttonStyle(.borderedProminent)
                        .tint(desk.voice)
                        .controlSize(.small)
                }
                .foregroundColor(desk.fg)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Capsule().fill(desk.rail).shadow(color: .black.opacity(0.25), radius: 12, y: 4))
                .padding(.bottom, 18)
            }
        }
    }

    // MARK: Data

    private struct DayGroup: Identifiable {
        let key: String
        let start: Date
        let items: [RecordingItem]
        var id: String { key }
    }

    private var days: [DayGroup] {
        let grouped = Dictionary(grouping: app.historyItems) { dayKeyFormatter.string(from: $0.timestamp) }
        var list = grouped.map { key, items in
            DayGroup(key: key, start: dayKeyFormatter.date(from: key) ?? Date(), items: items.sorted { $0.timestamp > $1.timestamp })
        }.sorted { $0.start > $1.start }
        let todayKey = dayKeyFormatter.string(from: Date())
        if app.historySearch.isEmpty, list.first?.key != todayKey {
            let start = Calendar.current.startOfDay(for: Date())
            list.insert(DayGroup(key: todayKey, start: start, items: []), at: 0)
        }
        return Array(list.prefix(14))
    }

    private var activeKey: String {
        if days.contains(where: { $0.key == app.deskDayKey }) { return app.deskDayKey }
        return days.first?.key ?? ""
    }

    private var activeItems: [RecordingItem] {
        days.first { $0.key == activeKey }?.items ?? []
    }

    private var featured: RecordingItem? { activeItems.first }

    private var earlier: [RecordingItem] { Array(activeItems.dropFirst().prefix(4)) }

    private var permissionNote: String? {
        switch (app.hasMicPermission, app.hasAccessibilityPermission) {
        case (false, false):
            return "Щоб Шепіт чув вас і вставляв текст сам, дозвольте мікрофон і вставку."
        case (false, true):
            return "Дозвольте мікрофон, інакше запис не почнеться."
        case (true, false):
            return "Дозвольте вставку, інакше текст доведеться вставляти вручну."
        case (true, true):
            return nil
        }
    }

    private func phrase(_ item: RecordingItem) -> String {
        if item.noVoice { return "Голосу не виявлено" }
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Порожній запис" : text
    }

    private func dayNumber(_ date: Date) -> String {
        String(Calendar.current.component(.day, from: date))
    }

    private func weekday(_ date: Date) -> String {
        weekdayFormatter.string(from: date)
            .replacingOccurrences(of: ".", with: "")
            .lowercased()
    }

    private func dayAccessibility(_ day: DayGroup) -> String {
        let count = day.items.count
        return "\(dayNumber(day.start)) \(weekday(day.start)), записів: \(count)"
    }
}
