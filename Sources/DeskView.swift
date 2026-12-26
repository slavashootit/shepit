import SwiftUI
import AppKit

/// Warm paper for the light theme, warm ink for the dark one. Orange is the voice, darker on paper so it can be read.
struct DeskPalette {
    var dark: Bool

    init(scheme: ColorScheme) { dark = scheme == .dark }

    var bg: Color { dark ? Color(red: 0.078, green: 0.071, blue: 0.055) : Color(red: 0.957, green: 0.937, blue: 0.902) }
    var rail: Color { dark ? Color(red: 0.063, green: 0.055, blue: 0.043) : Color(red: 0.922, green: 0.894, blue: 0.839) }
    var fg: Color { dark ? Color(red: 0.957, green: 0.933, blue: 0.902) : Color(red: 0.110, green: 0.098, blue: 0.078) }
    var muted: Color { dark ? Color(red: 0.639, green: 0.596, blue: 0.525) : Color(red: 0.455, green: 0.420, blue: 0.369) }
    var voice: Color { dark ? Theme.accent : Color(red: 0.627, green: 0.271, blue: 0.039) }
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
            if app.selectedSection == .history {
                historySheet
            } else {
                // Worked out once per redraw and handed down: regrouping on every row froze the tabs
                let board = makeBoard()
                rail(board)
                sheet(board)
            }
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

    private func rail(_ board: Board) -> some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(board.days) { day in
                    let on = day.key == board.activeKey
                    Button {
                        app.deskDayKey = day.key
                        app.deskFocusID = ""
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
                        // The whole column row is the target, not just the glyphs of the date
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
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

    private func sheet(_ board: Board) -> some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 0) {
            homeHeader
            if let note = permissionNote {
                permissionLine(note)
            }
            if let item = board.featured {
                Text(timeFormatter.string(from: item.timestamp))
                    .font(.system(size: 13))
                    .foregroundColor(desk.muted)
                    .padding(.top, 28)
                ScrollView {
                    Text(phrase(item))
                        .font(.system(size: 30, weight: .medium))
                        .foregroundColor(item.noVoice ? desk.muted : desk.fg)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: 640, alignment: .leading)
                }
                .frame(maxHeight: 240)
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
            earlierLines(board.earlier)
                .padding(.top, 20)
        }
        .padding(.horizontal, 40)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var homeHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Button(app.sessionPhase == .recording(handsFree: true) || app.sessionPhase == .recording(handsFree: false) ? "Зупинити" : "Записати") {
                    app.toggleRecordingFromMenuOrButton()
                }
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(scheme == .dark ? Theme.onAccent : .white)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Capsule().fill(desk.voice))
                Button(app.settings.activeMode.name) { app.selectedSection = .modes }
                    .buttonStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(desk.fg)
                    .help("Поточний режим. Відкрити Режими")
                Button(app.currentMicrophoneDisplayName) { app.selectedSection = .sound }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundColor(desk.muted)
                    .lineLimit(1)
                    .help("Поточний мікрофон. Відкрити Звук")
                Spacer(minLength: 8)
                Button("Знайти") { app.selectedSection = .history }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundColor(desk.muted)
            }
            HStack(spacing: 14) {
                ForEach(homeLinks, id: \.section) { link in
                    Button(link.title) { app.selectedSection = link.section }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(desk.voice)
                }
            }
            if !app.historySearch.isEmpty {
                searchField
            }
        }
        .padding(.top, 8)
    }

    private var homeLinks: [(title: String, section: AppSection)] {
        [
            ("Історія", .history),
            ("Статистика", .stats),
            ("Режими", .modes),
            ("Словник", .vocabulary),
            ("Налаштування", .configuration),
            ("Звук", .sound),
            ("Моделі", .models)
        ]
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Text("Пошук")
                .foregroundColor(desk.muted)
            TextField("", text: $app.historySearch)
                .textFieldStyle(.plain)
                .foregroundColor(desk.fg)
            if !app.historySearch.isEmpty {
                Button("Очистити") { app.historySearch = "" }
                    .buttonStyle(.plain)
                    .foregroundColor(desk.voice)
            }
        }
        .font(.system(size: 15))
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(desk.line).frame(height: 1) }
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
                if !app.hasAccessibilityPermission || app.pastesOnlyIntoChosenApps {
                    Button(app.pastesOnlyIntoChosenApps ? "Дозволити всюди" : "Дозволити вставку") { app.requestAccessibility() }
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

    private func earlierLines(_ earlier: [RecordingItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            if !earlier.isEmpty {
                Rectangle().fill(desk.line).frame(height: 1).padding(.bottom, 6)
                ForEach(earlier) { item in
                    Button {
                        app.deskFocusID = item.id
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
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Показати цю фразу")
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
            if hasAudio && item.isFailedRecognition {
                Button("Повторити") { app.retranscribeHistoryItem(item, engineChoice: .parakeet) }
                    .buttonStyle(.plain)
            } else if hasAudio && app.workerStatus.hasGroqKey {
                Button(item.netPending ? "Перевірити онлайн" : "Groq") {
                    app.retranscribeHistoryItem(item, engineChoice: .groq)
                }
                .buttonStyle(.plain)
                .disabled(!app.isOnline)
            }
            if item.llmPending && !item.noVoice {
                Button("Обробити ШІ") { app.applyAIToHistoryItem(item) }
                    .buttonStyle(.plain)
                    .disabled(!app.isOnline)
            }
            Menu {
                ForEach(app.settings.modes.filter { $0.name != item.modeName }) { mode in
                    Button(mode.name) { app.reprocessHistoryItem(item, as: mode) }
                }
            } label: {
                Text("Інший режим · \(item.modeName)")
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
                        .tint(Theme.accentDeep)
                        .controlSize(.small)
                        .keyboardShortcut("z", modifiers: .command)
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

    private struct Board {
        let days: [DayGroup]
        let activeKey: String
        let featured: RecordingItem?
        let earlier: [RecordingItem]
    }

    /// The rail covers two weeks; older phrases are in History. A search looks through everything.
    private static let railDays = 14

    private func makeBoard() -> Board {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var items = app.historyItems
        if app.historySearch.isEmpty,
           let cutoff = calendar.date(byAdding: .day, value: -(Self.railDays - 1), to: today) {
            items = items.filter { $0.timestamp >= cutoff }
        }
        var days = Dictionary(grouping: items) { calendar.startOfDay(for: $0.timestamp) }
            .map { start, group in
                DayGroup(key: dayKeyFormatter.string(from: start), start: start, items: group.sorted { $0.timestamp > $1.timestamp })
            }
            .sorted { $0.start > $1.start }
        if app.historySearch.isEmpty, days.first?.start != today {
            days.insert(DayGroup(key: dayKeyFormatter.string(from: today), start: today, items: []), at: 0)
        }
        let active = days.first { $0.key == app.deskDayKey } ?? days.first
        let dayItems = active?.items ?? []
        let featured = dayItems.first { $0.id == app.deskFocusID } ?? dayItems.first
        return Board(
            days: days,
            activeKey: active?.key ?? "",
            featured: featured,
            earlier: dayItems.filter { $0.id != featured?.id }
        )
    }

    private var permissionNote: String? {
        switch (app.hasMicPermission, app.hasAccessibilityPermission) {
        case (false, false):
            return "Щоб Шепіт чув вас і вставляв текст сам, дозвольте мікрофон і вставку."
        case (false, true):
            return "Дозвольте мікрофон, інакше запис не почнеться."
        case (true, false):
            return "Дозвольте вставку, інакше текст доведеться вставляти вручну."
        case (true, true):
            return app.pastesOnlyIntoChosenApps ? "Шепіт вставляє текст лише у вибрані програми." : nil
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

    // MARK: History

    private var historySheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                Button("Назад") {
                    app.historySearch = ""
                    app.selectedSection = .home
                }
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(desk.voice)
                Text("Історія")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(desk.fg)
                Spacer()
                if !app.historyItems.isEmpty {
                    Menu {
                        Button("Markdown (.md)") { _ = app.exportHistory(format: "md") }
                        Button("Текст (.txt)") { _ = app.exportHistory(format: "txt") }
                        Button("Субтитри (.srt)") { _ = app.exportHistory(format: "srt") }
                    } label: {
                        Text("Експорт")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            searchField
                .padding(.top, 14)
            if app.historyItems.isEmpty {
                emptySheet
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(app.historyItems) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(timeFormatter.string(from: item.timestamp))
                                    .font(.system(size: 13))
                                    .foregroundColor(desk.muted)
                                Text(phrase(item))
                                    .font(.system(size: 16))
                                    .foregroundColor(item.noVoice ? desk.muted : desk.fg)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                HStack(spacing: 12) {
                                    if !item.appName.isEmpty {
                                        Text(item.appName).foregroundColor(desk.muted)
                                    }
                                    Text(item.modeName).foregroundColor(desk.voice)
                                }
                                .font(.system(size: 13))
                                actions(for: item)
                            }
                            .padding(.bottom, 8)
                            .overlay(alignment: .bottom) { Rectangle().fill(desk.line).frame(height: 1) }
                        }
                    }
                    .padding(.top, 18)
                    .padding(.bottom, 24)
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Words, speed, saved time and the programs the phrases went into.
struct DeskStatsView: View {
    @ObservedObject var app: AppState
    @Environment(\.colorScheme) private var scheme
    private var desk: DeskPalette { DeskPalette(scheme: scheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    Button("Назад") { app.selectedSection = .home }
                        .buttonStyle(.plain)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(desk.voice)
                    Text("Статистика")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(desk.fg)
                    Spacer()
                    Picker("", selection: $app.statRange) {
                        ForEach(StatRange.allCases) { range in
                            Text(range.title).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 320)
                }
                HStack(alignment: .top, spacing: 28) {
                    stat("Слів", Fmt.number(app.stats.totalWords), "\(Fmt.number(app.stats.recordingsCount)) записів")
                    stat("Швидкість", "\(app.stats.averageWPM)", "слів за хвилину")
                    stat("Зекономлений час", app.stats.formattedSavedTime, "проти друку \(app.settings.typingBaselineWPM) слів/хв")
                    stat("Програми", "\(app.stats.appsUsedCount)", app.stats.peakHour.map { String(format: "пік о %02d:00", $0) } ?? "усі вікна")
                }
                .padding(.top, 8)
                // «Зекономлений час» is only honest against the author's own typing speed
                Stepper(
                    value: Binding(
                        get: { app.settings.typingBaselineWPM },
                        set: { app.settings.typingBaselineWPM = $0; app.reloadStats() }
                    ),
                    in: 20...100,
                    step: 5
                ) {
                    Text("Ваша швидкість друку: \(app.settings.typingBaselineWPM) слів/хв")
                        .font(.system(size: 13))
                        .foregroundColor(desk.muted)
                        .monospacedDigit()
                }
                Text("Активність за 14 днів")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(desk.muted)
                DailyActivityChart(app: app, series: app.stats.dailySeries)
                if !app.stats.topApps.isEmpty {
                    Text("Куди йшов текст")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(desk.muted)
                    let maxWords = max(1, app.stats.topApps.first?.words ?? 1)
                    ForEach(app.stats.topApps.prefix(6)) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.appName)
                                    .foregroundColor(desk.fg)
                                Spacer()
                                Text("\(Fmt.number(item.words)) слів")
                                    .foregroundColor(desk.muted)
                                    .monospacedDigit()
                            }
                            .font(.system(size: 13))
                            GeometryReader { geo in
                                Capsule()
                                    .fill(desk.voice.opacity(0.85))
                                    .frame(width: max(4, geo.size.width * CGFloat(item.words) / CGFloat(maxWords)))
                            }
                            .frame(height: 4)
                        }
                    }
                }
                if app.stats.streakDays > 0 {
                    Text("\(app.stats.streakDays) днів поспіль")
                        .font(.system(size: 13))
                        .foregroundColor(desk.muted)
                }
            }
            .padding(36)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(desk.bg)
    }

    private func stat(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(desk.muted)
            Text(value)
                .font(.system(size: 28, weight: .medium))
                .foregroundColor(desk.fg)
                .monospacedDigit()
            Text(detail)
                .font(.system(size: 12))
                .foregroundColor(desk.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
