import EventKit
import Foundation
import Observation

/// An open task from another app, offered as a one-tap intention on Setup.
/// PomoLedger only reads these; it never changes or completes the original.
nonisolated struct TaskSuggestion: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    /// Where it came from, e.g. "Reminders · Work" or "Tasks.md".
    let source: String
}

// MARK: - Markdown (Obsidian and any notes app that exports Markdown)

nonisolated enum MarkdownTaskParser {

    /// Text of every unchecked task line (`- [ ] text`, also `*` and `+`
    /// bullets, indented ones included). Checked items are ignored.
    static func openTasks(in text: String) -> [String] {
        var tasks: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let marker = trimmed.range(
                of: #"^[-*+]\s+\[ \]\s+"#, options: .regularExpression
            ) else { continue }
            let body = clean(String(trimmed[marker.upperBound...]))
            if !body.isEmpty { tasks.append(body) }
        }
        return tasks
    }

    /// Turns links into their label and drops Obsidian Tasks date/priority
    /// markers so the suggestion reads like a plain intention.
    private static func clean(_ text: String) -> String {
        var t = text
        // [[Note|label]] / [[Note]] -> label / Note
        t = t.replacingOccurrences(
            of: #"\[\[(?:[^\]|]*\|)?([^\]]*)\]\]"#, with: "$1", options: .regularExpression
        )
        // [label](url) -> label
        t = t.replacingOccurrences(
            of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression
        )
        // Tasks plugin metadata: 📅 2026-12-04, ⏳ …, 🛫 …, ➕ …, and priority marks
        t = t.replacingOccurrences(
            of: #"\s*[📅⏳🛫➕]\s*\d{4}-\d{2}-\d{2}"#, with: "", options: .regularExpression
        )
        t = t.replacingOccurrences(
            of: #"\s*[⏫🔼🔽🔺]"#, with: "", options: .regularExpression
        )
        return t.trimmingCharacters(in: .whitespaces)
    }
}

nonisolated enum MarkdownTaskSource {

    /// When pointed at a folder, only this many of the most recently edited
    /// Markdown files are read (non-recursive), so a big vault stays fast.
    static let maxFiles = 10
    /// Files larger than this are skipped.
    private static let maxFileBytes = 1_000_000

    /// Open tasks from a Markdown file, or from the newest `.md` files in a
    /// folder. Unreadable files (e.g. not yet downloaded from iCloud) are skipped.
    nonisolated static func suggestions(at url: URL) -> [TaskSuggestion] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }

        var files: [URL] = [url]
        if isDirectory.boolValue {
            let keys: [URLResourceKey] = [.contentModificationDateKey]
            let items = (try? fm.contentsOfDirectory(
                at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            )) ?? []
            files = items
                .filter { ["md", "markdown"].contains($0.pathExtension.lowercased()) }
                .sorted { modified($0) > modified($1) }
                .prefix(maxFiles)
                .map { $0 }
        }

        var result: [TaskSuggestion] = []
        for file in files {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= maxFileBytes,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let name = file.deletingPathExtension().lastPathComponent
            for task in MarkdownTaskParser.openTasks(in: text) {
                result.append(TaskSuggestion(id: "md:\(name):\(task)", text: task, source: name))
            }
        }
        return result
    }

    private nonisolated static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }
}

// MARK: - Reminders (EventKit, read-only)

/// Reads open reminders from the lists the user picked. Access is requested
/// only from Settings, when the user turns the feature on — never at launch.
@MainActor
enum RemindersImporter {

    private static let store = EKEventStore()

    static var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    static func requestAccess() async -> Bool {
        do {
            return try await store.requestFullAccessToReminders()
        } catch {
            print("[Reminders] Access request failed: \(error)")
            return false
        }
    }

    /// Reminder lists, sorted by title. Empty without access.
    static func lists() -> [(id: String, title: String)] {
        guard isAuthorized else { return [] }
        return store.calendars(for: .reminder)
            .map { (id: $0.calendarIdentifier, title: $0.title) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Incomplete reminders in the given lists: soonest due first, then by
    /// priority, then title. Empty without access or with no lists chosen.
    static func incomplete(in listIDs: Set<String>) async -> [TaskSuggestion] {
        guard isAuthorized, !listIDs.isEmpty else { return [] }
        let calendars = store.calendars(for: .reminder)
            .filter { listIDs.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }

        let predicate = store.predicateForIncompleteReminders(
            withDueDateStarting: nil, ending: nil, calendars: calendars
        )
        // Copy what we need into Sendable values inside the callback.
        let rows: [(suggestion: TaskSuggestion, due: Date?, priority: Int)] =
            await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { reminders in
                    let mapped = (reminders ?? []).compactMap { reminder -> (TaskSuggestion, Date?, Int)? in
                        let title = (reminder.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !title.isEmpty else { return nil }
                        let due = reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                        // 0 means "no priority"; sort it after 1 (high) … 9 (low).
                        let priority = reminder.priority == 0 ? 10 : Int(reminder.priority)
                        return (
                            TaskSuggestion(
                                id: reminder.calendarItemIdentifier,
                                text: title,
                                source: "Reminders \u{00B7} \(reminder.calendar.title)"
                            ),
                            due, priority
                        )
                    }
                    continuation.resume(returning: mapped)
                }
            }

        return rows.sorted { a, b in
            switch (a.due, b.due) {
            case let (x?, y?) where x != y: return x < y
            case (.some, .none): return true
            case (.none, .some): return false
            default: break
            }
            if a.priority != b.priority { return a.priority < b.priority }
            return a.suggestion.text.localizedCaseInsensitiveCompare(b.suggestion.text) == .orderedAscending
        }
        .map(\.suggestion)
    }
}

// MARK: - Suggestions shown on Setup

/// Gathers suggestions from whichever sources the user enabled in Settings.
/// Both are off by default; with neither on, nothing is read and no prompt
/// is ever shown.
@MainActor
@Observable
final class TaskSuggestionStore {

    private(set) var suggestions: [TaskSuggestion] = []

    static let remindersEnabledKey = "importRemindersEnabled"
    static let reminderListIDsKey  = "importReminderListIDs"   // newline-separated
    static let markdownEnabledKey  = "importMarkdownEnabled"
    static let tasksPathKey        = "customTasksPath"
    static let tasksBookmarkKey    = "customTasksBookmark"

    static func selectedListIDs() -> Set<String> {
        let raw = UserDefaults.standard.string(forKey: reminderListIDsKey) ?? ""
        return Set(raw.split(separator: "\n").map(String.init))
    }

    static func saveSelectedListIDs(_ ids: Set<String>) {
        UserDefaults.standard.set(ids.sorted().joined(separator: "\n"), forKey: reminderListIDsKey)
    }

    /// Re-reads every enabled source. Never prompts for permission: Reminders
    /// is skipped unless access was already granted from Settings.
    func refresh(store: SessionStore) async {
        let defaults = UserDefaults.standard
        var result: [TaskSuggestion] = []

        if defaults.bool(forKey: Self.remindersEnabledKey) {
            result += await RemindersImporter.incomplete(in: Self.selectedListIDs())
        }
        if defaults.bool(forKey: Self.markdownEnabledKey), let url = store.tasksSourceURL {
            result += await Task.detached { MarkdownTaskSource.suggestions(at: url) }.value
        }

        // Skip anything already tracked as a commitment, and repeats.
        var seen = Set(store.openCommitments.map { ParkedItem.normalized($0.text) })
        suggestions = result.filter { seen.insert(ParkedItem.normalized($0.text)).inserted }
    }
}
