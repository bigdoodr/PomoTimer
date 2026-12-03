import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Optional "morning briefing": a few sentences, written on-device by Apple
/// Intelligence, summarizing the last day worked on and what is still open.
///
/// Off by default, and invisible unless the on-device model is available — if
/// it isn't (older OS, ineligible device, Apple Intelligence off, model still
/// downloading) every entry point quietly does nothing. Nothing leaves the
/// device. At most one briefing is generated per calendar day.
@MainActor
@Observable
final class BriefingService {

    static let enabledKey   = "morningBriefingEnabled"
    private static let textKey      = "morningBriefingText"
    private static let generatedKey = "morningBriefingGeneratedDay"
    private static let dismissedKey = "morningBriefingDismissedDay"

    /// The briefing to show on the Resume card, if there is one for today.
    private(set) var briefing: String?

    /// True only when the on-device model can answer right now.
    nonisolated static var isModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// Shows today's briefing, generating it first if it hasn't been yet.
    /// Does nothing unless the user enabled it and the model is available.
    func refresh(store: SessionStore) async {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.enabledKey), Self.isModelAvailable else {
            briefing = nil
            return
        }

        let today = Self.dayString(Date())
        guard defaults.string(forKey: Self.dismissedKey) != today else {
            briefing = nil
            return
        }

        // Already written today: reuse it (no repeated model calls).
        if defaults.string(forKey: Self.generatedKey) == today {
            briefing = defaults.string(forKey: Self.textKey)
            return
        }

        guard let notes = Self.notes(from: store) else { briefing = nil; return }
        guard let text = await generate(from: notes) else { briefing = nil; return }

        defaults.set(text, forKey: Self.textKey)
        defaults.set(today, forKey: Self.generatedKey)
        briefing = text
    }

    /// Hides today's briefing; it won't be regenerated until tomorrow.
    func dismiss() {
        UserDefaults.standard.set(Self.dayString(Date()), forKey: Self.dismissedKey)
        briefing = nil
    }

    // MARK: - Source notes

    /// The most recent day's note plus what is still open, or nil when there
    /// is nothing worth summarizing. Built from the same data as the daily
    /// Markdown note, so the model only sees what the user recorded.
    private static func notes(from store: SessionStore) -> String? {
        let openCommitments = store.openCommitments
        guard let lastDay = store.sessions.map(\.date).max() else {
            return nil   // no history yet
        }

        var text = DailyNoteBuilder.markdown(
            date: lastDay,
            sessions: store.sessions.filter { $0.date == lastDay },
            commitments: store.commitments,
            tomorrowNote: store.tomorrowNote
        )

        // The builder only lists tomorrow's note when written on that day;
        // make sure a still-unread note is always included.
        if let note = store.tomorrowNote, !text.contains(note.text) {
            text += "\n## Note to self\n\n\(note.text)\n"
        }
        if !store.parkedItems.isEmpty {
            text += "\n## Parked for later\n\n"
            text += store.parkedItems.map { "- \($0.pickUpText)" }.joined(separator: "\n") + "\n"
        }
        guard !openCommitments.isEmpty || !store.sessions.isEmpty else { return nil }

        // Keep well inside the model's context window.
        return String(text.prefix(6000))
    }

    // MARK: - Generation

    func generate(from notes: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            do {
                let response = try await session.respond(
                    to: "Here are the user's notes:\n\n\(notes)"
                )
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            } catch {
                // Guardrails, unsupported language, context size, model
                // unavailable mid-call: fall back silently.
                print("[Briefing] Generation failed: \(error)")
                return nil
            }
        }
        #endif
        return nil
    }

    private static let instructions = """
        You write the short morning briefing in a focus-timer app. Using only the \
        notes you are given, write 3 to 4 friendly sentences in plain text, with no \
        lists, markdown, or emoji. Say what was worked on most recently, what is \
        still unfinished or open (commitments, parked items, a note to self), and \
        suggest a place to start. Never invent tasks, names, or details that are not \
        in the notes. If something is unclear, leave it out.
        """

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
