import AppIntents
import Foundation

/// "Add to PomoLedger" — lets any Shortcut hand PomoLedger a task, so tasks
/// from Things, Agenda, OmniFocus and the like can flow in without PomoLedger
/// integrating with each app. For example: Get Items (Things) → Repeat with
/// Each → Add to PomoLedger.
///
/// The task lands on the "You're tasked to" list. Runs in the background; it
/// never opens the app.
struct AddCommitmentIntent: AppIntent {

    static let title: LocalizedStringResource = "Add Task to PomoLedger"
    static let description = IntentDescription(
        "Adds a task to your \u{201C}You\u{2019}re tasked to\u{201D} list in PomoLedger."
    )

    @Parameter(title: "Task")
    var task: String

    @Parameter(title: "For", description: "An optional person or project.")
    var person: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$task) to PomoLedger") {
            \.$person
        }
    }

    // Touches the main-actor SessionStore, so the whole body runs there.
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AddCommitmentError.emptyTask }
        let who = (person ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let store = SessionStore.shared
        // Cold launch from Shortcuts: the app's own load may not have run yet.
        if !store.hasConfiguredStorage { await store.load() }
        guard store.hasConfiguredStorage else { throw AddCommitmentError.noFolder }

        // The side effect comes last, and a repeat run is a no-op, so a
        // restarted perform() can't add the task twice.
        let alreadyThere = store.openCommitments.contains {
            ParkedItem.normalized($0.text) == ParkedItem.normalized(text)
                && ParkedItem.normalized($0.person) == ParkedItem.normalized(who)
        }
        if alreadyThere {
            return .result(dialog: "That task is already on your list.")
        }
        store.addCommitment(text: text, person: who)
        return .result(dialog: "Added to your PomoLedger list.")
    }
}

enum AddCommitmentError: Error, CustomLocalizedStringResourceConvertible {
    case emptyTask
    case noFolder

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyTask: "The task was empty."
        case .noFolder: "Open PomoLedger and choose a storage folder in Settings first."
        }
    }
}

/// Makes the intent discoverable in Shortcuts, Spotlight and Siri.
struct PomoLedgerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddCommitmentIntent(),
            // Not "add … to \(.applicationName)": Siri reads that as adding to
            // a Reminders list named after the app and offers to create one.
            phrases: [
                "Add a \(.applicationName) task",
                "Create a \(.applicationName) task",
                "Add a \(.applicationName) commitment"
            ],
            shortTitle: "Add Task",
            systemImageName: "checklist"
        )
    }
}
