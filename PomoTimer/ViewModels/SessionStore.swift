import Foundation
import Combine

/// What the Resume card shows: the most recent session's next step and, if it
/// wasn't achieved, its intention. Also written to `resume.json` so the card
/// survives an archive/rollover of `recaps.json`.
struct ResumeItem: Codable, Equatable {
    var sessionEpoch: TimeInterval
    var nextStep: String
    var unfinishedIntention: String

    enum CodingKeys: String, CodingKey {
        case sessionEpoch        = "session_epoch"
        case nextStep            = "next_step"
        case unfinishedIntention = "unfinished_intention"
    }

    init(session: PomodoroSession) {
        sessionEpoch = session.startEpoch
        nextStep = session.nextStep
        unfinishedIntention = (!session.intention.isEmpty && !session.intentionAchieved)
            ? session.intention : ""
    }

    /// Stable identifier used to remember that the user dismissed this card.
    var id: String { String(sessionEpoch) }
    var isEmpty: Bool { nextStep.isEmpty && unfinishedIntention.isEmpty }
    /// Text for the "Pick up here" button: the next step, else the unfinished intention.
    var pickUpText: String { nextStep.isEmpty ? unfinishedIntention : nextStep }
}

/// Something the user promised to do ("I'm tasked to…"). Stored in
/// `commitments.json` next to `recaps.json`, separate from the session log so
/// archiving the recaps never touches open items.
struct Commitment: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var text: String
    /// Optional person or context the commitment is for.
    var person: String = ""
    var createdAt: Date
    var completedAt: Date?

    var isOpen: Bool { completedAt == nil }

    enum CodingKeys: String, CodingKey {
        case id, text, person
        case createdAt   = "created_at"
        case completedAt = "completed_at"
    }

    init(text: String, person: String = "", createdAt: Date = Date()) {
        self.text = text
        self.person = person
        self.createdAt = createdAt
    }

    /// Missing keys fall back to safe defaults so the file stays forward-compatible.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id          = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        text        = try c.decode(String.self, forKey: .text)
        person      = (try? c.decode(String.self, forKey: .person)) ?? ""
        createdAt   = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        completedAt = try? c.decode(Date.self, forKey: .completedAt)
    }
}

/// An unfinished thread set aside when the user started an unrelated task, so
/// the Resume card's "where you left off" lines aren't lost. Stored in
/// `parked.json` next to `recaps.json` (never touched by archiving).
struct ParkedItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var nextStep: String
    var intention: String
    var parkedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case nextStep  = "next_step"
        case intention
        case parkedAt  = "parked_at"
    }

    init(nextStep: String, intention: String, parkedAt: Date = Date()) {
        self.nextStep = nextStep
        self.intention = intention
        self.parkedAt = parkedAt
    }

    /// Missing keys fall back to safe defaults so the file stays forward-compatible.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id        = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        nextStep  = (try? c.decode(String.self, forKey: .nextStep)) ?? ""
        intention = (try? c.decode(String.self, forKey: .intention)) ?? ""
        parkedAt  = (try? c.decode(Date.self, forKey: .parkedAt)) ?? Date()
    }

    /// Text used to resume this item: the next step, else the intention.
    var pickUpText: String { nextStep.isEmpty ? intention : nextStep }

    /// True when `text` (an intention the user typed) refers to this item.
    func matches(_ text: String) -> Bool {
        let t = Self.normalized(text)
        guard !t.isEmpty else { return false }
        return t == Self.normalized(nextStep) || t == Self.normalized(intention)
    }

    static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// The "Anything you'll forget by tomorrow?" items entered on the summary
/// screen, one entry per thing. Stored in `tomorrow.json` next to
/// `recaps.json`; they lead the Resume card until each is checked off.
struct TomorrowNote: Codable, Equatable {
    var items: [String]
    /// When an item was last added.
    var createdAt: Date

    /// All items as one string, one per line (for the briefing's notes).
    var text: String { items.joined(separator: "\n") }

    enum CodingKeys: String, CodingKey {
        case items, text
        case createdAt = "created_at"
    }

    init(items: [String], createdAt: Date = Date()) {
        self.items = items
        self.createdAt = createdAt
    }

    /// Missing keys fall back to safe defaults so the file stays forward-compatible.
    /// Files written before the note held several items have a single `text`,
    /// which is split into one item per line.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let decoded = try? c.decode([String].self, forKey: .items) {
            items = decoded
        } else if let legacy = try? c.decode(String.self, forKey: .text) {
            items = legacy.components(separatedBy: .newlines)
        } else {
            items = []
        }
        items = items
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// Persists session data as a JSON array of PomodoroSession objects.
///
/// The user must choose a destination folder in Settings before any session
/// can be recorded — the app never creates files in iCloud or local Documents
/// on its own. The chosen folder is remembered via a security-scoped bookmark.
@MainActor
final class SessionStore: ObservableObject {

    /// How often the recaps file rolls over into a dated archive automatically.
    enum RolloverMode: String, CaseIterable, Identifiable {
        case off, weekly, monthly
        var id: String { rawValue }
        var label: String {
            switch self {
            case .off:     return "Off"
            case .weekly:  return "Weekly"
            case .monthly: return "Monthly"
            }
        }
    }

    // MARK: - Published
    @Published private(set) var sessions: [PomodoroSession] = []
    @Published private(set) var hasConfiguredStorage: Bool = false
    /// Resume state read from `resume.json`; used when `sessions` is empty
    /// (e.g. right after an archive/rollover).
    @Published private(set) var persistedResume: ResumeItem?
    /// All commitments, open and completed, oldest first.
    @Published private(set) var commitments: [Commitment] = []
    /// Unfinished threads set aside for later, newest first.
    @Published private(set) var parkedItems: [ParkedItem] = []
    /// The note left for the next day, if any.
    @Published private(set) var tomorrowNote: TomorrowNote?

    /// Commitments still waiting to be checked off; they carry forward across
    /// days and across archives of `recaps.json`.
    var openCommitments: [Commitment] {
        commitments.filter(\.isOpen).sorted { $0.createdAt < $1.createdAt }
    }

    /// What to show on the Resume card, or nil when there's nothing to resume.
    /// Built from the most recent session, falling back to `resume.json`.
    var resumeItem: ResumeItem? {
        let latest = sessions.max { $0.startEpoch < $1.startEpoch }
        guard let item = latest.map(ResumeItem.init(session:)) ?? persistedResume,
              !item.isEmpty else { return nil }
        return item
    }

    // MARK: - Settings keys (display path + bookmark data)

    static let customJSONDirectoryKey      = "customJSONDirectoryPath"
    static let customICSDirectoryKey       = "customICSDirectoryPath"
    static let customJSONBookmarkKey       = "customJSONDirectoryBookmark"
    static let customICSBookmarkKey        = "customICSDirectoryBookmark"

    // Daily Markdown note (off by default)
    static let dailyNoteEnabledKey         = "dailyNoteEnabled"
    static let customDailyDirectoryKey     = "customDailyDirectoryPath"
    static let customDailyBookmarkKey      = "customDailyDirectoryBookmark"

    // Automatic rollover settings
    static let autoRolloverModeKey         = "autoRolloverMode"        // RolloverMode.rawValue
    static let weeklyRolloverWeekdayKey    = "weeklyRolloverWeekday"   // 1 = Sun … 7 = Sat
    static let defaultWeekStartWeekday     = 2                          // Monday

    /// Parses a session `date` string ("YYYY-MM-DD").
    private static let dateParser: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // MARK: - Private

    private let filename = "recaps.json"

    private var recapsURL: URL? {
        didSet { hasConfiguredStorage = recapsURL != nil }
    }

    private var jsonScopedURL: URL?
    private var icsScopedURL: URL?
    private var dailyScopedURL: URL?
    private var tasksScopedURL: URL?

    // MARK: - Init

    /// The one store the app and the Shortcuts intent share. Adding a task
    /// through a separate instance would be overwritten by this one's next save.
    static let shared = SessionStore()

    init() {}

    // MARK: - Public API

    func load() async {
        recapsURL = resolveStorageURL()
        guard let url = recapsURL else { return }

        loadResume()
        loadCommitments()
        loadParked()
        loadTomorrowNote()

        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode([PomodoroSession].self, from: data)
            sessions = decoded.sorted { $0.startEpoch < $1.startEpoch }
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            // First launch — empty file is fine
            sessions = []
        } catch {
            print("[SessionStore] Load failed: \(error)")
        }

        // A new period may have begun while the app was closed.
        await performAutoRolloverIfNeeded()
    }

    func append(_ session: PomodoroSession) async {
        // Roll the previous period into an archive before the new session
        // starts populating a fresh file.
        await performAutoRolloverIfNeeded()
        sessions.append(session)
        await persist()
        persistResume(for: session)
        writeDailyNote(for: session.date)
    }

    /// Sessions from the last `days` days, today included, oldest first. Looks
    /// in the current recaps file and in any archived `recaps.*.json` beside
    /// it, so a week that straddles a rollover is still whole.
    func recentSessions(days: Int = 7) -> [PomodoroSession] {
        let calendar = Calendar.current
        guard let cutoff = calendar.date(
            byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: Date())
        ) else { return [] }

        var all = sessions
        if let dir = recapsURL?.deletingLastPathComponent(),
           let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil
           ) {
            for file in files {
                let name = file.lastPathComponent
                guard name.hasPrefix("recaps."), name.hasSuffix(".json"),
                      name != "recaps.json",
                      let data = try? Data(contentsOf: file),
                      let archived = try? JSONDecoder().decode([PomodoroSession].self, from: data)
                else { continue }
                all += archived
            }
        }

        var seen = Set<UUID>()
        return all
            .filter { $0.startDate >= cutoff && seen.insert($0.id).inserted }
            .sorted { $0.startEpoch < $1.startEpoch }
    }

    func deleteSession(id: UUID) async {
        sessions.removeAll { $0.id == id }
        await persist()
    }

    // MARK: - Archiving

    /// Archives the current `recaps.json`, renaming it for the date range it
    /// covers (e.g. `recaps.2026-05-28-thru-2026-06-02.json`), then starts a
    /// fresh empty recaps file. Returns the archive URL, or nil if there is
    /// nothing to archive.
    @discardableResult
    func archiveAndStartNew() async -> URL? {
        guard let url = recapsURL, !sessions.isEmpty else { return nil }

        let dates = sessions.map { $0.date }.sorted()
        let first = dates.first ?? dates.last ?? ""
        let last = dates.last ?? first
        let archiveName = "recaps.\(first)-thru-\(last).json"
        let archiveURL = url.deletingLastPathComponent().appendingPathComponent(archiveName)

        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: url.path) {
                if fm.fileExists(atPath: archiveURL.path) {
                    try fm.removeItem(at: archiveURL)
                }
                try fm.moveItem(at: url, to: archiveURL)
            }
            // Start fresh — persist() recreates recaps.json with an empty array.
            sessions = []
            await persist()
            return archiveURL
        } catch {
            print("[SessionStore] Archive failed: \(error)")
            return nil
        }
    }

    /// If automatic rollover is enabled and the recaps file holds sessions from
    /// a period that has already ended, archives them and starts a fresh file.
    func performAutoRolloverIfNeeded(now: Date = Date()) async {
        let defaults = UserDefaults.standard
        let mode = RolloverMode(
            rawValue: defaults.string(forKey: Self.autoRolloverModeKey) ?? ""
        ) ?? .off
        guard mode != .off, !sessions.isEmpty else { return }

        // Earliest date currently covered by the file.
        guard let earliest = sessions.map(\.date).min(),
              let earliestDate = Self.dateParser.date(from: earliest) else { return }

        let storedWeekday = defaults.integer(forKey: Self.weeklyRolloverWeekdayKey)
        let weekStart = storedWeekday == 0 ? Self.defaultWeekStartWeekday : storedWeekday
        let currentPeriodStart = Self.periodStart(
            for: now, mode: mode, weekStartWeekday: weekStart
        )

        // Anything dated before the current period belongs to a closed period.
        if earliestDate < currentPeriodStart {
            await archiveAndStartNew()
        }
    }

    /// First moment of the period (week or month) containing `date`.
    private static func periodStart(
        for date: Date, mode: RolloverMode, weekStartWeekday: Int
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        let startOfDay = calendar.startOfDay(for: date)
        switch mode {
        case .off:
            return startOfDay
        case .weekly:
            calendar.firstWeekday = weekStartWeekday
            return calendar.dateInterval(of: .weekOfYear, for: startOfDay)?.start ?? startOfDay
        case .monthly:
            return calendar.dateInterval(of: .month, for: startOfDay)?.start ?? startOfDay
        }
    }

    // MARK: - ICS export helpers

    /// Returns the URL of the ICS output directory.
    /// Uses a custom bookmark from Settings if configured, otherwise the `sessions/`
    /// subfolder next to `recaps.json`.
    var icsDirectoryURL: URL? {
        if let url = resolveBookmark(
            dataKey: Self.customICSBookmarkKey,
            pathKey: Self.customICSDirectoryKey,
            cached: &icsScopedURL
        ) {
            return ensureDirectory(url)
        }
        guard let sessionsDir = recapsURL?
            .deletingLastPathComponent()
            .appendingPathComponent("sessions") else { return nil }
        return ensureDirectory(sessionsDir)
    }

    // MARK: - Daily Markdown note

    /// Folder for the daily notes: the custom folder from Settings (e.g. an
    /// Obsidian vault), otherwise the `daily/` subfolder next to `recaps.json`.
    var dailyDirectoryURL: URL? {
        if let url = resolveBookmark(
            dataKey: Self.customDailyBookmarkKey,
            pathKey: Self.customDailyDirectoryKey,
            cached: &dailyScopedURL
        ) {
            return ensureDirectory(url)
        }
        guard let dir = recapsURL?
            .deletingLastPathComponent()
            .appendingPathComponent("daily") else { return nil }
        return ensureDirectory(dir)
    }

    /// Writes (overwrites) `YYYY-MM-DD.md` for `date` ("YYYY-MM-DD"; today if
    /// nil). Does nothing unless the user turned the feature on. Called after
    /// a session is saved and whenever the day's commitments or tomorrow note
    /// change, so the file always reflects the latest state.
    func writeDailyNote(for date: String? = nil) {
        guard UserDefaults.standard.bool(forKey: Self.dailyNoteEnabledKey),
              let dir = dailyDirectoryURL else { return }

        let day = date ?? Self.dateParser.string(from: Date())
        let daySessions = sessions.filter { $0.date == day }
        let url = dir.appendingPathComponent("\(day).md")
        // After an archive the day's sessions may be gone from memory; never
        // replace an existing note with an empty one.
        if daySessions.isEmpty, FileManager.default.fileExists(atPath: url.path) { return }

        let markdown = DailyNoteBuilder.markdown(
            date: day,
            sessions: daySessions,
            commitments: commitments,
            tomorrowNote: tomorrowNote
        )
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            print("[SessionStore] Daily note save failed: \(error)")
        }
    }

    func resetDailyDirectoryCache() {
        dailyScopedURL?.stopAccessingSecurityScopedResource()
        dailyScopedURL = nil
    }

    // MARK: - Markdown task source (read-only, for Task Suggestions)

    /// The file or folder chosen in Settings as a source of open `- [ ]`
    /// tasks, or nil if none is set.
    var tasksSourceURL: URL? {
        #if DEBUG
        if ScreenshotMode.isOn { return ScreenshotMode.tasksURL }
        #endif
        return resolveBookmark(
            dataKey: TaskSuggestionStore.tasksBookmarkKey,
            pathKey: TaskSuggestionStore.tasksPathKey,
            cached: &tasksScopedURL
        )
    }

    func resetTasksSourceCache() {
        tasksScopedURL?.stopAccessingSecurityScopedResource()
        tasksScopedURL = nil
    }

    // MARK: - Private

    /// Returns the recaps.json URL inside the user-selected directory, or nil
    /// if the user has not yet chosen a folder. The app never falls back to a
    /// system-chosen location.
    private func resolveStorageURL() -> URL? {
        #if DEBUG
        if ScreenshotMode.isOn { return ScreenshotMode.directory.appendingPathComponent(filename) }
        #endif
        guard let dir = resolveBookmark(
            dataKey: Self.customJSONBookmarkKey,
            pathKey: Self.customJSONDirectoryKey,
            cached: &jsonScopedURL
        ) else { return nil }
        return ensureDirectory(dir)?.appendingPathComponent(filename)
    }

    @discardableResult
    private func ensureDirectory(_ url: URL) -> URL? {
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true
            )
            return url
        } catch {
            print("[SessionStore] Could not create directory \(url.path): \(error)")
            return nil
        }
    }

    /// Resolves a security-scoped bookmark stored in UserDefaults.
    /// Returns nil if no bookmark is saved or if the path key is empty.
    private func resolveBookmark(
        dataKey: String, pathKey: String, cached: inout URL?
    ) -> URL? {
        if let cached { return cached }

        let defaults = UserDefaults.standard
        guard !(defaults.string(forKey: pathKey) ?? "").isEmpty,
              let data = defaults.data(forKey: dataKey) else { return nil }

        var isStale = false
        #if os(macOS)
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        #else
        guard let url = try? URL(
            resolvingBookmarkData: data,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        #endif

        if isStale {
            #if os(macOS)
            let fresh = try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            #else
            let fresh = try? url.bookmarkData()
            #endif
            if let fresh { defaults.set(fresh, forKey: dataKey) }
        }

        _ = url.startAccessingSecurityScopedResource()
        cached = url
        return url
    }

    /// Saves a security-scoped bookmark for a URL chosen by the user.
    static func saveBookmark(
        for url: URL, pathKey: String, bookmarkKey: String
    ) {
        _ = url.startAccessingSecurityScopedResource()
        defer { url.stopAccessingSecurityScopedResource() }

        let defaults = UserDefaults.standard
        defaults.set(url.path, forKey: pathKey)
        #if os(macOS)
        let data = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #else
        let data = try? url.bookmarkData()
        #endif
        if let data { defaults.set(data, forKey: bookmarkKey) }
    }

    func resetJSONDirectoryCache() {
        jsonScopedURL?.stopAccessingSecurityScopedResource()
        jsonScopedURL = nil
    }

    func resetICSDirectoryCache() {
        icsScopedURL?.stopAccessingSecurityScopedResource()
        icsScopedURL = nil
    }

    /// Clears a custom directory setting and its bookmark.
    static func clearBookmark(pathKey: String, bookmarkKey: String) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: pathKey)
        defaults.removeObject(forKey: bookmarkKey)
    }

    // MARK: - Commitments (commitments.json, next to recaps.json)
    //
    // Deliberately a separate file: archiveAndStartNew() / auto-rollover only
    // move recaps.json, so open commitments are never wiped by an archive.

    private var commitmentsURL: URL? {
        recapsURL?.deletingLastPathComponent().appendingPathComponent("commitments.json")
    }

    private func loadCommitments() {
        guard let url = commitmentsURL,
              let data = try? Data(contentsOf: url) else {
            commitments = []   // no file in this folder yet (or the folder changed)
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        commitments = (try? decoder.decode([Commitment].self, from: data)) ?? []
    }

    /// Adds an open commitment. Ignored when `text` is blank.
    func addCommitment(text: String, person: String = "") {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        commitments.append(Commitment(
            text: trimmed,
            person: person.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
        persistCommitments()
        writeDailyNote()
    }

    /// Checks a commitment off. Completed items stay in the file as a record.
    func completeCommitment(id: UUID) {
        guard let index = commitments.firstIndex(where: { $0.id == id }) else { return }
        commitments[index].completedAt = Date()
        persistCommitments()
        writeDailyNote()
    }

    private func persistCommitments() {
        guard let url = commitmentsURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(commitments).write(to: url, options: .atomicWrite)
        } catch {
            print("[SessionStore] Commitments save failed: \(error)")
        }
    }

    // MARK: - Parked items (parked.json, next to recaps.json)

    private var parkedURL: URL? {
        recapsURL?.deletingLastPathComponent().appendingPathComponent("parked.json")
    }

    private func loadParked() {
        guard let url = parkedURL,
              let data = try? Data(contentsOf: url) else {
            parkedItems = []   // no file in this folder yet (or the folder changed)
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        parkedItems = (try? decoder.decode([ParkedItem].self, from: data)) ?? []
    }

    /// Called as a session starts from Setup. Starting a parked item picks it
    /// up (removes it from the list); starting something unrelated to the
    /// current Resume item parks that item instead of letting it be replaced.
    /// A blank intention changes nothing — there's no way to tell if it's a switch.
    func handleSessionStart(intention: String, resume: ResumeItem?) {
        guard !ParkedItem.normalized(intention).isEmpty else { return }
        var changed = false

        if parkedItems.contains(where: { $0.matches(intention) }) {
            parkedItems.removeAll { $0.matches(intention) }
            changed = true
        }

        if let resume, !resume.isEmpty {
            let candidate = ParkedItem(
                nextStep: resume.nextStep, intention: resume.unfinishedIntention
            )
            let continuing = candidate.matches(intention)
            let alreadyParked = parkedItems.contains {
                $0.nextStep == candidate.nextStep && $0.intention == candidate.intention
            }
            if !continuing && !alreadyParked {
                parkedItems.insert(candidate, at: 0)
                changed = true
            }
        }

        if changed { persistParked() }
    }

    func removeParked(id: UUID) {
        parkedItems.removeAll { $0.id == id }
        persistParked()
    }

    private func persistParked() {
        guard let url = parkedURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(parkedItems).write(to: url, options: .atomicWrite)
        } catch {
            print("[SessionStore] Parked save failed: \(error)")
        }
    }

    // MARK: - Tomorrow note (tomorrow.json, next to recaps.json)

    private var tomorrowURL: URL? {
        recapsURL?.deletingLastPathComponent().appendingPathComponent("tomorrow.json")
    }

    private func loadTomorrowNote() {
        guard let url = tomorrowURL,
              let data = try? Data(contentsOf: url) else {
            tomorrowNote = nil   // no file in this folder yet (or the folder changed)
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let note = try? decoder.decode(TomorrowNote.self, from: data)
        tomorrowNote = (note?.items.isEmpty == false) ? note : nil
    }

    /// Adds something to remember for tomorrow. Items accumulate, so an
    /// unread earlier one is never lost; blanks and exact repeats are ignored.
    /// Returns true when the item was added.
    @discardableResult
    func addTomorrowItem(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var items = tomorrowNote?.items ?? []
        guard !trimmed.isEmpty,
              !items.contains(where: { ParkedItem.normalized($0) == ParkedItem.normalized(trimmed) })
        else { return false }
        items.append(trimmed)
        tomorrowNote = TomorrowNote(items: items)
        persistTomorrowNote()
        writeDailyNote()
        return true
    }

    /// Removes one item (checked off, or entered by mistake). The note
    /// disappears when its last item goes.
    func removeTomorrowItem(_ text: String) {
        guard var note = tomorrowNote else { return }
        note.items.removeAll { $0 == text }
        tomorrowNote = note.items.isEmpty ? nil : note
        persistTomorrowNote()
    }

    func clearTomorrowNote() {
        tomorrowNote = nil
        persistTomorrowNote()
    }

    private func persistTomorrowNote() {
        guard let url = tomorrowURL else { return }
        do {
            guard let note = tomorrowNote else {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(note).write(to: url, options: .atomicWrite)
        } catch {
            print("[SessionStore] Tomorrow note save failed: \(error)")
        }
    }

    // MARK: - Resume state (resume.json, next to recaps.json)

    private var resumeURL: URL? {
        recapsURL?.deletingLastPathComponent().appendingPathComponent("resume.json")
    }

    private func loadResume() {
        guard let url = resumeURL,
              let data = try? Data(contentsOf: url) else { return }
        persistedResume = try? JSONDecoder().decode(ResumeItem.self, from: data)
    }

    /// Records the newest session's resume info so it outlives an archive
    /// of recaps.json.
    private func persistResume(for session: PomodoroSession) {
        let item = ResumeItem(session: session)
        persistedResume = item
        guard let url = resumeURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(item).write(to: url, options: .atomicWrite)
        } catch {
            print("[SessionStore] Resume save failed: \(error)")
        }
    }

    private func persist() async {
        guard let url = recapsURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(sessions)
            try data.write(to: url, options: .atomicWrite)
        } catch {
            print("[SessionStore] Save failed: \(error)")
        }
    }
}
