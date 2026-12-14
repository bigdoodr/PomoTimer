import Foundation
import Observation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// What the recap screen offers after you describe the session. Either may be
/// nil when the recap doesn't support a good suggestion.
nonisolated struct RecapSuggestions: Equatable, Sendable {
    var nextStep: String?
    var calendarTitle: String?
}

#if canImport(FoundationModels)
/// The structured shape requested from the on-device model.
@available(iOS 26, macOS 26, *)
@Generable
struct GeneratedRecapSuggestions {
    @Guide(description: "One short line, under 12 words, naming the concrete next action to take when work resumes, phrased as an action (for example 'Reply to the vendor about the benchmark'). Use only what the recap says is unfinished or still to do. Empty if the recap does not make a next step clear.")
    var nextStep: String

    @Guide(description: "A calendar event title of 3 to 7 words describing what was worked on, in plain text with no quotes, emoji, or trailing period (for example 'CIS Level 1 follow-ups').")
    var calendarTitle: String
}
#endif

/// Optional suggestions on the recap screen: a "where I left off / next step"
/// line and a calendar title, written on-device by Apple Intelligence from the
/// recap you just typed.
///
/// Off by default, and invisible unless the on-device model is available.
/// Nothing is filled in for you: suggestions appear as chips you can tap.
/// Anything that looks like a password or access token is never suggested.
@MainActor
@Observable
final class RecapSuggestionService {

    static let enabledKey = "recapSuggestionsEnabled"

    private(set) var suggestions = RecapSuggestions()
    private var lastRecap = ""

    /// A recap shorter than this isn't enough to say anything useful.
    private static let minimumRecapLength = 25

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey) && BriefingService.isModelAvailable
    }

    /// Generates suggestions for the recap as typed so far. The caller waits
    /// for a pause in typing first. Fails quietly: no suggestions, no error.
    func refresh(recap: String, intention: String) async {
        let text = recap.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isEnabled, text.count >= Self.minimumRecapLength else {
            suggestions = RecapSuggestions()
            return
        }
        guard text != lastRecap else { return }   // nothing new to say
        lastRecap = text
        suggestions = await generate(recap: text, intention: intention) ?? RecapSuggestions()
    }

    func generate(recap: String, intention: String) async -> RecapSuggestions? {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            var prompt = "Recap of the focus session:\n\(recap)"
            if !intention.isEmpty { prompt = "Intention for the session: \(intention)\n\n" + prompt }
            do {
                let response = try await session.respond(
                    to: prompt, generating: GeneratedRecapSuggestions.self
                )
                return RecapSuggestions(
                    nextStep: Self.clean(response.content.nextStep, maxLength: 100),
                    calendarTitle: Self.clean(response.content.calendarTitle, maxLength: 60)
                )
            } catch {
                // Guardrails, unsupported language, model unavailable mid-call:
                // fall back silently.
                print("[RecapSuggestions] Generation failed: \(error)")
                return nil
            }
        }
        #endif
        return nil
    }

    /// One tidy line, or nil when it is empty, too long, or looks like a secret.
    private static func clean(_ text: String, maxLength: Int) -> String? {
        var line = text.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}"))
        while line.hasSuffix(".") { line.removeLast() }
        guard !line.isEmpty, line.count <= maxLength,
              !SecretFilter.looksLikeSecret(line) else { return nil }
        return BriefingService.sentenceCased(line)
    }

    private static let instructions = """
        You help someone wrap up a focus session in a timer app. From the recap \
        they wrote, suggest a next step and a calendar title. Use only what the \
        recap and intention say; never invent tasks, names, or details. Keep both \
        suggestions short, in plain text. Leave the next step empty when nothing \
        is clearly left to do.
        """
}
