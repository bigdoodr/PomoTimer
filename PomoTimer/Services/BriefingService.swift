import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What the briefing card shows: a short summary plus a few intentions drawn
/// from unfinished work the summary mentions.
nonisolated struct BriefingResult: Codable, Equatable, Sendable {
    var summary: String
    /// Raw suggestions from the model; filter with `BriefingService.visibleIntentions`.
    var intentions: [String]
}

#if canImport(FoundationModels)
/// The structured shape requested from the on-device model.
@available(iOS 26, macOS 26, *)
@Generable
struct GeneratedBriefing {
    @Guide(description: "A friendly briefing of 3 to 4 sentences in plain text, written to the user as 'you'.")
    var summary: String

    @Guide(
        description: "Up to 3 short intentions, each under 8 words and phrased as an action, for unfinished work the notes mention that is NOT already listed under Commitments, Parked for later, or Where I left off. Empty if there is none.",
        .count(0...3)
    )
    var intentions: [String]
}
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
    private static let resultKey    = "morningBriefingResult"
    private static let generatedKey = "morningBriefingGeneratedDay"
    /// Bump when the briefing's format changes, so a result cached by older
    /// code is regenerated instead of reused for the rest of the day.
    private static let formatVersion = 2
    private static let dismissedKey = "morningBriefingDismissedDay"

    /// The briefing to show, if there is one for today.
    private(set) var briefing: BriefingResult?

    /// True only when the on-device model can answer right now.
    nonisolated static var isModelAvailable: Bool {
        #if DEBUG
        if ScreenshotMode.isOn { return true }
        #endif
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

        #if DEBUG
        if ScreenshotMode.isOn { briefing = ScreenshotMode.briefing; return }
        #endif

        let today = Self.dayString(Date())
        guard defaults.string(forKey: Self.dismissedKey) != today else {
            briefing = nil
            return
        }

        // Already written today: reuse it (no repeated model calls).
        let cacheTag = "\(today)#\(Self.formatVersion)"
        if defaults.string(forKey: Self.generatedKey) == cacheTag,
           let data = defaults.data(forKey: Self.resultKey),
           let cached = try? JSONDecoder().decode(BriefingResult.self, from: data) {
            briefing = cached
            return
        }

        guard let notes = Self.notes(from: store) else { briefing = nil; return }
        guard let result = await generate(from: notes) else { briefing = nil; return }

        if let data = try? JSONEncoder().encode(result) {
            defaults.set(data, forKey: Self.resultKey)
            defaults.set(cacheTag, forKey: Self.generatedKey)
        }
        briefing = result
    }

    /// Hides today's briefing; it won't be regenerated until tomorrow.
    func dismiss() {
        UserDefaults.standard.set(Self.dayString(Date()), forKey: Self.dismissedKey)
        briefing = nil
    }

    // MARK: - Suggested intentions

    /// The briefing's intentions minus anything already visible elsewhere on
    /// Setup (open commitments, parked items, the Resume lines) or already
    /// typed. Checked here, not left to the model, and evaluated against the
    /// live store so completing a commitment updates it.
    static func visibleIntentions(
        for briefing: BriefingResult, store: SessionStore, currentIntention: String
    ) -> [String] {
        // A commitment's "for" line (e.g. an issue title) counts as shown too.
        var known: [String] = store.openCommitments.flatMap { [$0.text, $0.person] }
        known += store.parkedItems.flatMap { [$0.nextStep, $0.intention] }
        if let resume = store.resumeItem {
            known += [resume.nextStep, resume.unfinishedIntention]
        }
        known.append(currentIntention)
        let knownNormalized = known.map(ParkedItem.normalized).filter { !$0.isEmpty }

        var accepted: [String] = []
        var taken = knownNormalized   // also catches repeats within the list
        for raw in briefing.intentions {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let n = ParkedItem.normalized(text)
            guard !n.isEmpty, text.count <= 90,
                  !taken.contains(where: { overlaps($0, n) }) else { continue }
            accepted.append(text)
            taken.append(n)
        }
        return Array(accepted.prefix(3))
    }

    /// Equal, one contains the other (when the shorter is long enough to be
    /// meaningful), or most of the shorter one's words appear in the other —
    /// so "continue macos support standards" matches "macos support standards
    /// & other inbox followups".
    private static func overlaps(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        if short.count >= 8 && long.contains(short) { return true }

        let shortWords = words(short), longWords = words(long)
        guard shortWords.count >= 2 else { return false }
        let shared = shortWords.intersection(longWords).count
        return Double(shared) / Double(shortWords.count) >= 0.6
    }

    /// Lowercased words of three or more letters/digits.
    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 })
    }

    /// Capitalizes the first letter of the text and of each sentence. The
    /// structured output tends to come back all lowercase.
    static func sentenceCased(_ text: String) -> String {
        var result = ""
        var capitalizeNext = true
        for character in text {
            if capitalizeNext, character.isLetter {
                result += character.uppercased()
                capitalizeNext = false
            } else {
                result.append(character)
                if character.isLetter || character.isNumber { capitalizeNext = false }
            }
            if ".!?".contains(character) { capitalizeNext = true }
        }
        return result
    }

    // MARK: - Source notes

    /// The most recent day's note plus what is still open, or nil when there
    /// is nothing worth summarizing. Built from the same data as the daily
    /// Markdown note, so the model only sees what the user recorded.
    private static func notes(from store: SessionStore) -> String? {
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
        if let note = store.tomorrowNote {
            let missing = note.items.filter { !text.contains($0) }
            if !missing.isEmpty {
                text += "\n## Note to self\n\n"
                text += missing.map { "- \($0)" }.joined(separator: "\n") + "\n"
            }
        }
        if !store.parkedItems.isEmpty {
            text += "\n## Parked for later\n\n"
            text += store.parkedItems.map { "- \($0.pickUpText)" }.joined(separator: "\n") + "\n"
        }

        // Keep well inside the model's context window.
        return String(text.prefix(6000))
    }

    // MARK: - Generation

    func generate(from notes: String) async -> BriefingResult? {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            do {
                let response = try await session.respond(
                    to: "Here are the user's notes:\n\n\(notes)",
                    generating: GeneratedBriefing.self
                )
                let summary = response.content.summary
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !summary.isEmpty else { return nil }
                return BriefingResult(
                    summary: Self.sentenceCased(summary),
                    intentions: response.content.intentions.map(Self.sentenceCased)
                )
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
        notes you are given, address the reader as "you" — never use "I" or "we". \
        Say what you most recently worked on, what is still unfinished or open \
        (commitments, parked items, a note to self), and suggest a place to start. \
        Use plain text with no lists, markdown, or emoji. Never invent tasks, names, \
        or details that are not in the notes. If something is unclear, leave it out.
        """

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
