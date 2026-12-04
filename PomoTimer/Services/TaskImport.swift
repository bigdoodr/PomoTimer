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
    /// For a subtask: the task it sits under in the source (Markdown only —
    /// EventKit doesn't expose Reminders subtasks).
    var parent: String? = nil
    /// The heading it was found under in the source, if any.
    var section: String? = nil

    /// What goes in the Intention field. A subtask keeps its parent for
    /// context ("Review GH Repo Updates: Mongoose"), since it may be cryptic alone.
    var intentionText: String { parent.map { "\($0): \(text)" } ?? text }
}

/// A task and the open subtasks under it, so Setup can show the source's
/// grouping instead of a flat list. A standalone task is a thread of one.
nonisolated struct SuggestionThread: Identifiable, Equatable, Sendable {
    let id: String
    /// The parent task's text, or the task itself when it has no subtasks.
    let title: String
    let source: String
    let section: String?
    /// The thread's own task, when it is itself still open (a finished or
    /// struck-through parent only provides context for its subtasks).
    var pickable: TaskSuggestion?
    var children: [TaskSuggestion]

    /// Groups suggestions by their parent, keeping the order they first appear.
    static func threads(from suggestions: [TaskSuggestion]) -> [SuggestionThread] {
        func key(_ source: String, _ section: String?, _ title: String) -> String {
            let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return "\(source)|\(section ?? "")|\(normalized)"
        }
        var order: [String] = []
        var byKey: [String: SuggestionThread] = [:]

        for suggestion in suggestions {
            let title = suggestion.parent ?? suggestion.text
            let k = key(suggestion.source, suggestion.section, title)
            if byKey[k] == nil {
                byKey[k] = SuggestionThread(
                    id: k, title: title, source: suggestion.source,
                    section: suggestion.section, pickable: nil, children: []
                )
                order.append(k)
            }
            if suggestion.parent == nil {
                byKey[k]?.pickable = suggestion
            } else {
                byKey[k]?.children.append(suggestion)
            }
        }
        return order.compactMap { byKey[$0] }
    }
}

/// Keeps anything that looks like a password or access token out of the
/// suggestion list. A suggestion is copied into the Intention field and from
/// there into recaps, calendar events and daily notes, so a secret picked by
/// accident would be written to all of them.
nonisolated enum SecretFilter {

    private static let knownPrefixes = [
        "github_pat_", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "glpat-",
        "xoxb-", "xoxp-", "xoxa-", "sk-", "sk_live_", "rk_live_", "pk_live_",
        "AKIA", "ASIA", "AIza", "ya29.", "eyJ"
    ]

    static func looksLikeSecret(_ text: String) -> Bool {
        if text.contains("-----BEGIN") { return true }
        // Check word by word, so "pw: ghp_…" is caught as well as a bare token.
        return text.split(whereSeparator: \.isWhitespace).contains { word in
            isSecretWord(String(word).trimmingCharacters(in: .punctuationCharacters))
        }
    }

    private static func isSecretWord(_ word: String) -> Bool {
        guard word.count >= 20, !word.contains("://") else { return false }

        // Well-known token formats.
        if knownPrefixes.contains(where: { word.hasPrefix($0) }) { return true }

        // Long hex strings (hashes, API keys).
        if word.count >= 32, word.allSatisfy(\.isHexDigit) { return true }

        // Long, mixed-case, letters-and-digits strings with few separators:
        // random-looking, unlike words, slugs, or file names.
        let tokenCharacters = word.allSatisfy { $0.isLetter || $0.isNumber || "_-+=/".contains($0) }
        let separators = word.filter { "_-+=/".contains($0) }.count
        return word.count >= 28 && tokenCharacters && separators <= 2
            && word.contains(where: \.isUppercase) && word.contains(where: \.isLowercase)
            && word.contains(where: \.isNumber)
    }
}

// MARK: - Markdown (Obsidian and any notes app that exports Markdown)

nonisolated struct ParsedTask: Equatable, Sendable {
    var text: String
    /// Unchecked, not struck through, and not just a link.
    var isOpen: Bool
    /// Text of the task this one is nested under (in any state).
    var parent: String?
    /// The nearest heading above it.
    var section: String?
}

nonisolated enum MarkdownTaskParser {

    /// Every checklist item (`- [ ]` / `- [x]`, also `*` and `+` bullets), with
    /// the heading it sits under and the task it is nested beneath. Finished
    /// and struck-through items are kept so their open subtasks still know
    /// their parent; they just aren't `isOpen`.
    static func parse(_ text: String) -> [ParsedTask] {
        struct Frame { var indent: Int; var text: String }
        var stack: [Frame] = []
        var section: String?
        var result: [ParsedTask] = []

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // A heading starts a new section and ends any nesting above it.
            if let heading = trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                let title = clean(String(trimmed[heading.upperBound...]))
                section = title.isEmpty ? nil : title
                stack.removeAll()
                continue
            }

            guard let marker = trimmed.range(
                of: #"^[-*+]\s+\[([ xX])\]\s+"#, options: .regularExpression
            ) else { continue }
            let isChecked = !trimmed[marker].contains("[ ]")
            let raw = String(trimmed[marker.upperBound...]).trimmingCharacters(in: .whitespaces)
            // A fully struck-through item (~~like this~~) is a dropped task.
            let isStruck = raw.count > 4 && raw.hasPrefix("~~") && raw.hasSuffix("~~")
            let body = clean(raw)

            // Whatever is shallower than this line and still on the stack is its parent.
            let indent = indentWidth(of: line)
            while let top = stack.last, top.indent >= indent { stack.removeLast() }
            let parent = stack.last.flatMap { $0.text.isEmpty ? nil : $0.text }
            stack.append(Frame(indent: indent, text: body))

            guard !body.isEmpty else { continue }
            // A bare link is reference material, not something to focus on.
            let isLinkOnly = body.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil
            result.append(ParsedTask(
                text: body,
                isOpen: !isChecked && !isStruck && !isLinkOnly,
                parent: parent,
                section: section
            ))
        }
        return result
    }

    /// Text of every open task, flat (no structure).
    static func openTasks(in text: String) -> [String] {
        parse(text).filter(\.isOpen).map(\.text)
    }

    /// Width of the leading whitespace; a tab counts as four spaces.
    private static func indentWidth(of line: String) -> Int {
        var width = 0
        for character in line {
            if character == " " { width += 1 }
            else if character == "\t" { width += 4 }
            else { break }
        }
        return width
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
        // Bold / strikethrough / inline-code markers around the text
        for marker in ["**", "__", "~~", "`"] {
            t = t.replacingOccurrences(of: marker, with: "")
        }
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

            // Within a file, sections headed by a date come first, newest first
            // (notes usually grow downward, so today sits at the bottom); the
            // rest keep their file order. The sort is stable.
            let open = MarkdownTaskParser.parse(text).filter(\.isOpen)
            let dated = open.enumerated().map { index, task in
                (index: index, task: task, date: task.section.flatMap(date(inHeading:)))
            }
            let ordered = dated.sorted { a, b in
                switch (a.date, b.date) {
                case let (x?, y?) where x != y: return x > y
                case (.some, .none): return true
                case (.none, .some): return false
                default: return a.index < b.index
                }
            }
            for entry in ordered {
                let task = entry.task
                result.append(TaskSuggestion(
                    id: "md:\(name):\(task.section ?? ""):\(task.parent ?? ""):\(task.text)",
                    text: task.text,
                    source: name,
                    parent: task.parent,
                    section: task.section
                ))
            }
        }
        return result
    }

    /// A date in a heading like "Thursday, Dec 3" or "2026-12-03". Headings
    /// with no digit ("Friday", "Ideas") are treated as undated, because the
    /// date detector would read a bare weekday as the coming one.
    private nonisolated static func date(inHeading heading: String) -> Date? {
        guard heading.contains(where: \.isNumber),
              let detector = try? NSDataDetector(
                types: NSTextCheckingResult.CheckingType.date.rawValue
              ) else { return nil }
        let range = NSRange(heading.startIndex..., in: heading)
        return detector.firstMatch(in: heading, options: [], range: range)?.date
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
    /// The same suggestions grouped by parent task, for display.
    private(set) var threads: [SuggestionThread] = []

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

        // Never offer anything that looks like a password or access token. A
        // secret parent is dropped as a label too, so it can't leak that way.
        result = result.compactMap { suggestion in
            guard !SecretFilter.looksLikeSecret(suggestion.text) else { return nil }
            var kept = suggestion
            if let parent = kept.parent, SecretFilter.looksLikeSecret(parent) { kept.parent = nil }
            return kept
        }

        // Skip anything already tracked as a commitment, and repeats.
        var seen = Set(store.openCommitments.map { ParkedItem.normalized($0.text) })
        suggestions = result.filter {
            seen.insert(ParkedItem.normalized($0.intentionText)).inserted
        }
        threads = SuggestionThread.threads(from: suggestions)
    }
}
