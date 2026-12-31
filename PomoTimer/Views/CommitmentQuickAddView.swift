import SwiftUI

/// "I'm tasked to…" quick entry. Collapsed to a single row until tapped, so it
/// costs almost no space on the recap and summary screens.
///
/// `onDark` switches the palette for the dark BreakTransitionView styling.
/// The screen that shows this owns the draft, because folding or unfolding an
/// iPhone Duo rebuilds this view mid-entry. That screen also saves anything
/// typed but not yet added when it goes away, so tapping Start Break (or Start
/// Fresh) never silently drops it.
struct CommitmentQuickAddView: View {

    @ObservedObject var store: SessionStore
    @Binding var draft: Draft
    var onDark: Bool = false

    struct Draft {
        var expanded = false
        var text = ""
        var person = ""
        /// Commitments added while the screen has been up, shown as confirmation.
        var addedThisVisit: [String] = []

        /// Saves the entry (if any) and clears the fields for another.
        mutating func commit(to store: SessionStore) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            store.addCommitment(text: trimmed, person: person)
            addedThisVisit.append(trimmed)
            text = ""
            person = ""
        }
    }

    private var primary: Color { onDark ? .white : .primary }
    private var secondary: Color { onDark ? .white.opacity(0.7) : .secondary }
    private var placeholder: Color { onDark ? .white.opacity(0.5) : .secondary }
    private var fieldFill: Color { onDark ? .white.opacity(0.1) : Color.pomoSurface }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                draft.expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                    Text("I\u{2019}m tasked to\u{2026}")
                    Spacer(minLength: 0)
                    Image(systemName: draft.expanded ? "chevron.up" : "plus")
                        .font(.caption)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(secondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if draft.expanded {
                field("The task, e.g. Send the budget draft", text: $draft.text)
                    .onSubmit(commit)
                field("For (optional): a person or project", text: $draft.person)
                    .onSubmit(commit)

                Button(action: commit) {
                    Label("Add", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(onDark ? Color.pomoMint : Color.pomoIndigo)
                .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // Offset IDs, since the same text could be added twice.
            ForEach(Array(draft.addedThisVisit.enumerated()), id: \.offset) { _, item in
                Label("Saved: \(item)", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: draft.expanded)
        // Once the next item is being typed, the old confirmation is just clutter.
        .onChange(of: draft.text) { _, newValue in
            if !newValue.isEmpty { draft.addedThisVisit = [] }
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundStyle(placeholder))
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(fieldFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(secondary.opacity(0.3), lineWidth: 1)
                    )
            )
            .foregroundStyle(primary)
    }

    private func commit() { draft.commit(to: store) }
}
