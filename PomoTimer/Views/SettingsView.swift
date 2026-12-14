import SwiftUI
import UniformTypeIdentifiers
import EventKit

struct SettingsView: View {

    @EnvironmentObject var store: SessionStore
    @EnvironmentObject var calendarService: CalendarService

    @AppStorage(SessionStore.customJSONDirectoryKey) private var customJSONPath: String = ""
    @AppStorage(SessionStore.customICSDirectoryKey) private var customICSPath: String = ""
    @AppStorage(SessionStore.customDailyDirectoryKey) private var customDailyPath: String = ""
    @AppStorage(SessionStore.dailyNoteEnabledKey) private var dailyNoteEnabled = false
    @AppStorage(BriefingService.enabledKey) private var briefingEnabled = false
    @AppStorage(RecapSuggestionService.enabledKey) private var recapSuggestionsEnabled = false
    @AppStorage(TaskSuggestionStore.remindersEnabledKey) private var remindersEnabled = false
    @AppStorage(TaskSuggestionStore.markdownEnabledKey) private var markdownImportEnabled = false
    @AppStorage(TaskSuggestionStore.tasksPathKey) private var customTasksPath: String = ""
    @AppStorage(CalendarService.selectedCalendarIdentifierKey) private var selectedCalendarID: String = ""
    @AppStorage(SessionStore.autoRolloverModeKey) private var rolloverModeRaw: String = SessionStore.RolloverMode.off.rawValue
    @AppStorage(SessionStore.weeklyRolloverWeekdayKey) private var rolloverWeekday: Int = SessionStore.defaultWeekStartWeekday
#if os(macOS)
    @AppStorage(MacWindowManager.cornerPreferenceKey) private var cornerPreferenceRaw: String = WindowCorner.none.rawValue
#endif

    private enum PickerTarget { case json, ics, daily }
    @State private var activePickerTarget: PickerTarget?
    @State private var showPicker = false

    @State private var availableCalendars: [EKCalendar] = []
    @State private var reminderLists: [(id: String, title: String)] = []
    @State private var selectedReminderLists: Set<String> = []
    @State private var remindersMessage: String?
    @State private var showTasksPicker = false
    @State private var showArchiveConfirm = false
    @State private var archiveResultMessage: String?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 24) {
                    directorySection(
                        title: "JSON Recaps",
                        icon: "doc.text.fill",
                        currentPath: jsonDisplayPath,
                        isCustom: !customJSONPath.isEmpty,
                        onPick: {
                            activePickerTarget = .json
                            showPicker = true
                        },
                        onReset: {
                            store.resetJSONDirectoryCache()
                            SessionStore.clearBookmark(
                                pathKey: SessionStore.customJSONDirectoryKey,
                                bookmarkKey: SessionStore.customJSONBookmarkKey
                            )
                            customJSONPath = ""
                            Task { await store.load() }
                        }
                    )

                    directorySection(
                        title: "ICS Calendar Files",
                        icon: "calendar",
                        currentPath: icsDisplayPath,
                        isCustom: !customICSPath.isEmpty,
                        onPick: {
                            activePickerTarget = .ics
                            showPicker = true
                        },
                        onReset: {
                            store.resetICSDirectoryCache()
                            SessionStore.clearBookmark(
                                pathKey: SessionStore.customICSDirectoryKey,
                                bookmarkKey: SessionStore.customICSBookmarkKey
                            )
                            customICSPath = ""
                        }
                    )

                    dailyNoteSection

                    taskSuggestionsSection

                    // Only offered where the on-device model can run.
                    if BriefingService.isModelAvailable {
                        briefingSection
                        recapSuggestionsSection
                    }

                    calendarSection

#if os(macOS)
                    windowCornerSection
#endif

                    archiveSection

                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
            }
        }
        .frame(minWidth: 400, minHeight: 340)
        .background(Color.pomoBackground)
        .task { availableCalendars = await calendarService.loadWritableCalendars() }
        .confirmationDialog(
            "Archive current recaps and start a new file?",
            isPresented: $showArchiveConfirm,
            titleVisibility: .visible
        ) {
            Button("Archive & Start New", role: .destructive) {
                Task {
                    if let url = await store.archiveAndStartNew() {
                        archiveResultMessage = "Archived as \u{201C}\(url.lastPathComponent)\u{201D}"
                    } else {
                        archiveResultMessage = "Nothing to archive yet."
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current recaps.json is renamed for the dates it covers, and a fresh empty file is started.")
        }
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            switch activePickerTarget {
            case .json:
                store.resetJSONDirectoryCache()
                SessionStore.saveBookmark(
                    for: url,
                    pathKey: SessionStore.customJSONDirectoryKey,
                    bookmarkKey: SessionStore.customJSONBookmarkKey
                )
                customJSONPath = url.path
                Task { await store.load() }
            case .ics:
                store.resetICSDirectoryCache()
                SessionStore.saveBookmark(
                    for: url,
                    pathKey: SessionStore.customICSDirectoryKey,
                    bookmarkKey: SessionStore.customICSBookmarkKey
                )
                customICSPath = url.path
            case .daily:
                store.resetDailyDirectoryCache()
                SessionStore.saveBookmark(
                    for: url,
                    pathKey: SessionStore.customDailyDirectoryKey,
                    bookmarkKey: SessionStore.customDailyBookmarkKey
                )
                customDailyPath = url.path
                store.writeDailyNote()
            case .none:
                break
            }
        }
    }

    // MARK: - Subviews

    private var header: some View {
        HStack {
            Text("Settings")
                .font(.title2.bold())
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private func directorySection(
        title: String,
        icon: String,
        currentPath: String,
        isCustom: Bool,
        onPick: @escaping () -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: isCustom ? "folder.fill" : "folder.badge.questionmark")
                        .foregroundStyle(isCustom ? Color.pomoIndigo : .secondary)
                        .frame(width: 18)
                    Text(currentPath)
                        .font(.subheadline)
                        .foregroundStyle(isCustom ? .primary : .secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer()
                }

                HStack(spacing: 12) {
                    Button("Choose Folder\u{2026}", action: onPick)
                        .buttonStyle(.bordered)

                    if isCustom {
                        Button("Clear", action: onReset)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                }
            }
            .padding(14)
            .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    // MARK: - Daily Markdown note

    private var dailyNoteSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $dailyNoteEnabled) {
                    Label("Daily Markdown Note", systemImage: "note.text")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .onChange(of: dailyNoteEnabled) { _, enabled in
                    if enabled { store.writeDailyNote() }
                }

                Text("Writes one plain Markdown file per day (YYYY-MM-DD.md) with your intentions, recaps, interruptions, where you left off, commitments, and your note for tomorrow. Point it at an Obsidian vault if you like. Files are only written to the folder you choose here or the one next to your recaps, and nothing leaves your device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if dailyNoteEnabled {
                directorySection(
                    title: "Daily Note Folder",
                    icon: "folder",
                    currentPath: dailyDisplayPath,
                    isCustom: !customDailyPath.isEmpty,
                    onPick: {
                        activePickerTarget = .daily
                        showPicker = true
                    },
                    onReset: {
                        store.resetDailyDirectoryCache()
                        SessionStore.clearBookmark(
                            pathKey: SessionStore.customDailyDirectoryKey,
                            bookmarkKey: SessionStore.customDailyBookmarkKey
                        )
                        customDailyPath = ""
                        store.writeDailyNote()
                    }
                )
            }
        }
    }

    // MARK: - Morning briefing (Apple Intelligence)

    private var briefingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $briefingEnabled) {
                Label("Morning Briefing", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Text("Once a day, Apple Intelligence writes a short summary on your Resume card of what you last worked on and what is still open. It runs entirely on this device, so nothing is sent anywhere, and it only uses what you have recorded in PomoLedger.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var recapSuggestionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $recapSuggestionsEnabled) {
                Label("Recap Suggestions", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Text("After you describe a session, Apple Intelligence can suggest a next step and a calendar title. Nothing is filled in for you: tap a suggestion to use it. It runs entirely on this device, uses only your recap, and never suggests anything that looks like a password or access token.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Task suggestions

    /// Turning Reminders on is the only thing that asks for permission.
    private var remindersToggle: Binding<Bool> {
        Binding(
            get: { remindersEnabled },
            set: { wantsOn in
                guard wantsOn else {
                    remindersEnabled = false
                    remindersMessage = nil
                    return
                }
                Task {
                    if await RemindersImporter.requestAccess() {
                        remindersEnabled = true
                        remindersMessage = nil
                        loadReminderLists()
                    } else {
                        remindersEnabled = false
                        remindersMessage = "PomoLedger doesn\u{2019}t have access to Reminders. You can allow it in the system Privacy settings."
                    }
                }
            }
        )
    }

    private func loadReminderLists() {
        reminderLists = RemindersImporter.lists()
        selectedReminderLists = TaskSuggestionStore.selectedListIDs()
            .intersection(Set(reminderLists.map(\.id)))
    }

    private func reminderListBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selectedReminderLists.contains(id) },
            set: { isOn in
                if isOn { selectedReminderLists.insert(id) } else { selectedReminderLists.remove(id) }
                TaskSuggestionStore.saveSelectedListIDs(selectedReminderLists)
            }
        )
    }

    private var taskSuggestionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Task Suggestions", systemImage: "checklist")
                .font(.headline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                Text("Offer open tasks from other apps as one-tap suggestions on the Setup screen. PomoLedger only reads them. It never changes or completes anything, and nothing leaves your device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("For safety, anything that looks like a password or access token (a long, random-looking string) is never shown, because a suggestion you pick is saved into your recaps, calendar events and daily notes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Reminders", isOn: remindersToggle)

                if let remindersMessage {
                    Text(remindersMessage)
                        .font(.caption)
                        .foregroundStyle(Color.pomoRed)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if remindersEnabled {
                    Text("Reminders are grouped by list. Apple doesn\u{2019}t share subtasks or sections with other apps, so those show as separate items.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if reminderLists.isEmpty {
                        Text("No reminder lists found.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Lists to include")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(reminderLists, id: \.id) { list in
                            Toggle(list.title, isOn: reminderListBinding(list.id))
                        }
                    }
                }

                Divider().padding(.vertical, 2)

                Toggle("Markdown tasks (Obsidian, notes)", isOn: $markdownImportEnabled)

                if markdownImportEnabled {
                    HStack(spacing: 6) {
                        Image(systemName: customTasksPath.isEmpty ? "doc.badge.questionmark" : "doc.text.fill")
                            .foregroundStyle(customTasksPath.isEmpty ? .secondary : Color.pomoIndigo)
                            .frame(width: 18)
                        Text(customTasksPath.isEmpty ? "No file or folder selected" : abbreviate(customTasksPath))
                            .font(.subheadline)
                            .foregroundStyle(customTasksPath.isEmpty ? .secondary : .primary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Spacer()
                    }
                    HStack(spacing: 12) {
                        Button("Choose File or Folder\u{2026}") { showTasksPicker = true }
                            .buttonStyle(.bordered)
                        if !customTasksPath.isEmpty {
                            Button("Clear") {
                                store.resetTasksSourceCache()
                                SessionStore.clearBookmark(
                                    pathKey: TaskSuggestionStore.tasksPathKey,
                                    bookmarkKey: TaskSuggestionStore.tasksBookmarkKey
                                )
                                customTasksPath = ""
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                        }
                    }
                    Text("Reads unchecked \u{201C}- [ ]\u{201D} items from the file, or from the \(MarkdownTaskSource.maxFiles) most recently edited .md files in the folder. Indented subtasks stay under their parent, headings are kept, and sections headed by a date come first, newest first. Struck-through items and bare links are skipped.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
        }
        .task {
            if remindersEnabled { loadReminderLists() }
        }
        .fileImporter(
            isPresented: $showTasksPicker,
            allowedContentTypes: tasksPickerTypes,
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            store.resetTasksSourceCache()
            SessionStore.saveBookmark(
                for: url,
                pathKey: TaskSuggestionStore.tasksPathKey,
                bookmarkKey: TaskSuggestionStore.tasksBookmarkKey
            )
            customTasksPath = url.path
        }
    }

    /// A folder, or a single plain-text / Markdown file.
    private var tasksPickerTypes: [UTType] {
        var types: [UTType] = [.folder, .plainText]
        if let markdown = UTType("net.daringfireball.markdown") { types.append(markdown) }
        return types
    }

    // MARK: - Calendar selection

    private var calendarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Calendar for Events", systemImage: "calendar.badge.plus")
                .font(.headline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                if availableCalendars.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar.badge.exclamationmark")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text("No calendars available. Grant Calendar access to choose one.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer()
                    }
                } else {
                    Picker("Save events to", selection: $selectedCalendarID) {
                        Text("Default Calendar").tag("")
                        ForEach(availableCalendars, id: \.calendarIdentifier) { calendar in
                            Text(calendar.title).tag(calendar.calendarIdentifier)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
            .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
        }
    }

#if os(macOS)
    // MARK: - Window corner (macOS only)

    private var windowCornerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Window Position", systemImage: "macwindow")
                .font(.headline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Snap the focus and mini-player windows to a screen corner when a session starts. You can still drag the window freely after it snaps.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Picker("Preferred corner", selection: $cornerPreferenceRaw) {
                    ForEach(WindowCorner.allCases) { corner in
                        Text(corner.label).tag(corner.rawValue)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
        }
    }
#endif

    // MARK: - Archive recaps

    private var archiveSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Reports & Archiving", systemImage: "archivebox.fill")
                .font(.headline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Archive the current recaps and begin a fresh file, ready for the next reporting period.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Button("Archive & Start New File\u{2026}") {
                    showArchiveConfirm = true
                }
                .buttonStyle(.bordered)
                .disabled(store.sessions.isEmpty)

                if let archiveResultMessage {
                    Text(archiveResultMessage)
                        .font(.caption)
                        .foregroundStyle(Color.pomoIndigo)
                }

                Divider()
                    .padding(.vertical, 4)

                Picker("Automatic rollover", selection: $rolloverModeRaw) {
                    ForEach(SessionStore.RolloverMode.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }

                if rolloverModeRaw == SessionStore.RolloverMode.weekly.rawValue {
                    Picker("Week starts on", selection: $rolloverWeekday) {
                        ForEach(weekdayOptions, id: \.weekday) { option in
                            Text(option.name).tag(option.weekday)
                        }
                    }
                }

                Text(rolloverDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    /// Weekday choices (1 = Sunday … 7 = Saturday) using localized names.
    private var weekdayOptions: [(weekday: Int, name: String)] {
        let symbols = Calendar.current.weekdaySymbols   // index 0 = Sunday
        return symbols.enumerated().map { (weekday: $0.offset + 1, name: $0.element) }
    }

    private var rolloverDescription: String {
        switch SessionStore.RolloverMode(rawValue: rolloverModeRaw) ?? .off {
        case .off:
            return "Recaps keep accumulating until you archive manually."
        case .weekly:
            let day = weekdayOptions.first { $0.weekday == rolloverWeekday }?.name ?? "Monday"
            return "Recaps from the previous week are archived automatically when a new week begins on \(day)."
        case .monthly:
            return "Recaps from the previous month are archived automatically when a new month begins."
        }
    }

    // MARK: - Display paths

    private var jsonDisplayPath: String {
        customJSONPath.isEmpty ? "No folder selected" : abbreviate(customJSONPath)
    }

    private var icsDisplayPath: String {
        if !customICSPath.isEmpty { return abbreviate(customICSPath) }
        if !customJSONPath.isEmpty { return abbreviate(customJSONPath) + "/sessions" }
        return "No folder selected"
    }

    private var dailyDisplayPath: String {
        if !customDailyPath.isEmpty { return abbreviate(customDailyPath) }
        if !customJSONPath.isEmpty { return abbreviate(customJSONPath) + "/daily" }
        return "No folder selected"
    }

    private func abbreviate(_ path: String) -> String {
        if let home = NSHomeDirectory() as String?, path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        // Folders picked via the document picker (Files app, iCloud Drive,
        // "On My iPhone") resolve to a File Provider path that never starts
        // with our sandbox's home directory — fall back to just the folder
        // name so we never show raw internal container paths.
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().lastPathComponent
        return parent.isEmpty ? url.lastPathComponent : "\u{2026}/\(parent)/\(url.lastPathComponent)"
    }
}

#Preview {
    SettingsView()
        .environmentObject(SessionStore())
        .environmentObject(CalendarService())
}
