import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A written summary of the last seven days. The counts come from the
/// recorded sessions themselves, never from the model.
nonisolated struct WeeklySummary: Codable, Equatable, Sendable {
    var overview: String
    var highlights: [String]
    var carryOver: [String]
    var sessionCount: Int
    var focusMinutes: Int
    var generatedAt: Date

    /// "12 sessions · 5 h 10 min focused"
    var statsLine: String {
        let hours = focusMinutes / 60, minutes = focusMinutes % 60
        let time = hours > 0 ? "\(hours) h \(minutes) min" : "\(minutes) min"
        return "\(sessionCount) session\(sessionCount == 1 ? "" : "s") \u{00B7} \(time) focused"
    }

    /// Plain text for sharing or pasting into notes.
    var shareText: String {
        var text = "Week in review\n\(statsLine)\n\n\(overview)\n"
        if !highlights.isEmpty {
            text += "\nHighlights\n" + highlights.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        if !carryOver.isEmpty {
            text += "\nCarrying over\n" + carryOver.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        return text
    }
}

#if canImport(FoundationModels)
/// The structured shape requested from the on-device model.
@available(iOS 26, macOS 26, *)
@Generable
struct GeneratedWeeklySummary {
    @Guide(description: "3 to 4 sentences in plain text, written to the user as 'you', summarizing what they focused on across the week and any pattern worth noticing. Do not state session counts or minutes.")
    var overview: String

    @Guide(
        description: "Up to 5 short highlights, each under 14 words, naming concrete things that were accomplished. Empty if nothing stands out.",
        .count(0...5)
    )
    var highlights: [String]

    @Guide(
        description: "Up to 3 short items, each under 14 words, that are still unfinished or still to do as of the most recent day in the notes. Leave out anything a later day shows as done. Empty if none.",
        .count(0...3)
    )
    var carryOver: [String]
}
#endif

/// Writes a "week in review" on demand, on-device, from the last seven days of
/// recaps (including archived recap files). Runs only when the user asks for
/// it from the History screen, and is hidden when the model is unavailable.
@MainActor
@Observable
final class WeeklySummaryService {

    enum State: Equatable {
        case idle
        case working
        case ready(WeeklySummary)
        case empty        // no sessions in the last seven days
        case failed
    }

    private(set) var state: State = .idle

    /// A summary is reused until a session is added, or the day changes.
    private struct Cached: Codable {
        var day: String
        var sessionCount: Int
        var summary: WeeklySummary
    }
    private static let cacheKey = "weeklySummaryCache"

    /// Shows today's summary again if nothing has been recorded since.
    func loadCached(store: SessionStore) {
        #if DEBUG
        if ScreenshotMode.isOn {
            state = .ready(ScreenshotMode.weeklySummary(for: store.recentSessions()))
            return
        }
        #endif
        guard case .idle = state,
              let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let cached = try? Self.decoder.decode(Cached.self, from: data),
              cached.day == Self.dayString(Date()),
              cached.sessionCount == store.recentSessions().count else { return }
        state = .ready(cached.summary)
    }

    func generate(store: SessionStore) async {
        let sessions = store.recentSessions()
        guard !sessions.isEmpty else { state = .empty; return }
        state = .working

        let notes = Self.notes(from: sessions, store: store)
        guard let draft = await write(from: notes) else { state = .failed; return }

        let summary = WeeklySummary(
            overview: draft.overview,
            highlights: draft.highlights,
            carryOver: draft.carryOver,
            sessionCount: sessions.count,
            focusMinutes: sessions.reduce(0) { $0 + $1.durationMinutes },
            generatedAt: Date()
        )
        if let data = try? Self.encoder.encode(
            Cached(day: Self.dayString(Date()), sessionCount: sessions.count, summary: summary)
        ) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
        state = .ready(summary)
    }

    // MARK: - Notes for the model

    /// Newest days first, trimmed to fit the model's context window; older
    /// days are dropped before newer ones.
    static func notes(from sessions: [PomodoroSession], store: SessionStore) -> String {
        let byDay = Dictionary(grouping: sessions, by: \.date)
        var blocks: [String] = []
        var length = 0
        let limit = 6000

        for day in byDay.keys.sorted(by: >) {
            var block = "## \(day)\n"
            for s in (byDay[day] ?? []).sorted(by: { $0.startEpoch < $1.startEpoch }) {
                block += "- \(s.durationMinutes) min"
                if !s.intention.isEmpty {
                    block += ", intention: \(clip(s.intention, 120))" + (s.intentionAchieved ? "" : " (not finished)")
                }
                if !s.recap.isEmpty { block += ". Recap: \(clip(s.recap, 220))" }
                if s.endedEarly {
                    block += ". Ended early" + (s.interruptionReason.isEmpty ? "" : ": \(clip(s.interruptionReason, 60))")
                }
                if !s.nextStep.isEmpty { block += ". Next: \(clip(s.nextStep, 100))" }
                block += "\n"
            }
            guard length + block.count <= limit else { break }
            blocks.append(block)
            length += block.count
        }

        var text = blocks.joined(separator: "\n")
        let open = store.openCommitments.prefix(8).map { "- \(clip($0.text, 100))" }
        if !open.isEmpty { text += "\n## Open commitments\n" + open.joined(separator: "\n") + "\n" }
        let parked = store.parkedItems.prefix(5).map { "- \(clip($0.pickUpText, 100))" }
        if !parked.isEmpty { text += "\n## Parked for later\n" + parked.joined(separator: "\n") + "\n" }
        return text
    }

    private static func clip(_ text: String, _ length: Int) -> String {
        var oneLine = text.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Fields are joined with ". ", so drop a closing period rather than double it.
        while oneLine.hasSuffix(".") { oneLine.removeLast() }
        return oneLine.count <= length ? oneLine : String(oneLine.prefix(length)) + "\u{2026}"
    }

    // MARK: - Generation

    struct Draft {
        var overview: String
        var highlights: [String]
        var carryOver: [String]
    }

    func write(from notes: String) async -> Draft? {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            do {
                let response = try await session.respond(
                    to: "Here are the user's focus-session notes for the last seven days:\n\n\(notes)",
                    generating: GeneratedWeeklySummary.self
                )
                let overview = Self.tidy(response.content.overview, maxLength: 700)
                guard let overview else { return nil }
                return Draft(
                    overview: overview,
                    highlights: response.content.highlights.compactMap { Self.tidy($0, maxLength: 120) },
                    carryOver: response.content.carryOver.compactMap { Self.tidy($0, maxLength: 120) }
                )
            } catch {
                // Guardrails, unsupported language, context size, model
                // unavailable mid-call: report a quiet failure.
                print("[WeeklySummary] Generation failed: \(error)")
                return nil
            }
        }
        #endif
        return nil
    }

    /// Trims, sentence-cases, and drops anything empty, too long, or that looks
    /// like a password or access token.
    private static func tidy(_ text: String, maxLength: Int) -> String? {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line.count <= maxLength,
              !SecretFilter.looksLikeSecret(line) else { return nil }
        return BriefingService.sentenceCased(line)
    }

    private static let instructions = """
        You write a short weekly review for someone who tracks focus sessions in \
        a timer app. Using only the notes you are given, address the reader as \
        "you" — never "I" or "we". Describe what they worked on, what they got \
        done, and what is still open. The notes run from the newest day to the \
        oldest: something marked as a next step on an older day is finished if a \
        newer day's recap says it was done, so do not list it as open. Stay close \
        to the notes' own wording. Use plain text with no markdown or emoji. \
        Never invent tasks, names, numbers, or details that are not in the notes.
        """

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
