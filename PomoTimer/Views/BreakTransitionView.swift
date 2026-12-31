import SwiftUI

/// Phase 3 — Blur screen, collect recap, optionally mark intention achieved,
/// choose break length, and set the calendar event title.
/// Mirrors phase_break_transition in PomoTimerSD.zsh
/// (--blurscreen, --textfield editor, --selecttitle Break Length, --button2 "5 More Minutes").
///
/// On macOS the ScreenBlurManager overlay is already showing behind this window.
/// On iOS this view fills the screen with a deep background, approximating the blur.
struct BreakTransitionView: View {

    @EnvironmentObject var vm: TimerViewModel

    @State private var recap: String = ""
    @State private var selectedBreakMinutes: Int = 5
    @State private var intentionAchieved: Bool = false
    @State private var calendarTitle: String = ""
    @State private var interruptionChoice: String? = nil
    @State private var interruptionNote: String = ""
    @State private var nextStep: String = ""
    @State private var editingCalendarTitle: Bool = false
    /// Optional on-device suggestions for the next step and calendar title.
    @State private var suggester = RecapSuggestionService()
    @State private var commitmentDraft = CommitmentQuickAddView.Draft()
    @FocusState private var recapFocused: Bool
    /// Stays true through the moment a fold or unfold takes the focus away.
    @State private var typingRecap = false
    @Environment(\.displayFold) private var fold

    /// Quick-tap answers to "What pulled you away?" (shown only when the
    /// session was ended early).
    private let interruptionOptions = ["Meeting", "Message", "Walk-up", "Finished Early", "Other"]

    private let breakOptions: [(label: String, minutes: Int)] = [
        ("5 min — Standard",    5),
        ("10 min — Extended",   10),
        ("15 min — Long Break", 15),
        ("30 min — Lunch",      30),
        ("60 min — Long Lunch", 60),
        ("No Break; Done for Now", 0),
    ]

    var body: some View {
        ZStack {
            // Deep backdrop (iOS blur stand-in; on macOS the NSPanel handles this)
            Color.black.opacity(0.72)
                .ignoresSafeArea()

            if let fold {
                FoldSplit(fold: fold) {
                    // The recap leads: it's the one thing that has to be filled in.
                    FoldPane {
                        recapSection
                        sessionSections
                        followUpSections
                    }
                } second: {
                    FoldPane {
                        completionBadge
                        breakLengthSection
                        actionButtons
                    }
                }
            } else {
                singleColumn
            }
        }
        .onAppear {
            calendarTitle = defaultCalendarTitle
            #if DEBUG
            if ScreenshotMode.isOn {
                recap = ScreenshotMode.recapText
                nextStep = ScreenshotMode.nextStep
                interruptionChoice = "Meeting"
                return   // no keyboard over the form
            }
            #endif
            recapFocused = true
            typingRecap = true
            // Split around a fold, the editor isn't on screen yet and that request is dropped.
            if fold != nil { refocusRecap() }
        }
        // Folding or unfolding rebuilds the editor, which puts the keyboard away. Bring it back
        // if the recap was being typed.
        .onChange(of: fold == nil) { _, _ in
            if typingRecap { refocusRecap() }
        }
        .onChange(of: recapFocused) { _, focused in
            if focused {
                typingRecap = true
            } else {
                // Wait out a rebuild before taking it as done.
                Task {
                    try? await Task.sleep(for: .milliseconds(900))
                    if !recapFocused { typingRecap = false }
                }
            }
        }
        .onDisappear { commitmentDraft.commit(to: vm.sessionStore) }
        .onChange(of: intentionAchieved) { _, achieved in
            // Auto-fill the title from the intention when the user marks it
            // achieved; reset to the default when they uncheck it.
            calendarTitle = achieved && !vm.currentIntention.isEmpty
                ? vm.currentIntention
                : defaultCalendarTitle
        }
        // Suggestions (when turned on) appear after a pause in typing; each new
        // keystroke cancels the wait and starts it again.
        .task(id: recap) {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await suggester.refresh(recap: recap, intention: vm.currentIntention)
        }
    }

    private var singleColumn: some View {
        GeometryReader { proxy in
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 0)

                completionBadge
                sessionSections
                recapSection
                followUpSections
                breakLengthSection
                actionButtons

                Spacer(minLength: 0)
            }
            .padding(.vertical, 20)
            .frame(minHeight: proxy.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
        }
        .containerRelativeFrame(.horizontal) { width, _ in
            width * 0.88
        }
    }

    // MARK: - Subviews

    private var completionBadge: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 40))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.pomoRed, Color.pomoMint)
            Text("Session \(vm.sessionCount) Complete!")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("You focused for **\(vm.elapsedFocusMinutes) min**. Nice work.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }

    /// How the session went: its intention and what cut it short.
    @ViewBuilder
    private var sessionSections: some View {
        // Intention section (only shown when one was set)
        if !vm.currentIntention.isEmpty {
            intentionSection
        }
        // Interruption reason (only when the session was ended early)
        if vm.endedEarly {
            interruptionSection
        }
    }

    private var recapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("What did you work on?", systemImage: "pencil.line")
                    .font(.headline)
                    .foregroundStyle(.white)
                // Folded like a laptop, the keyboard covers the buttons below the fold.
                if recapFocused, fold?.runsAcross == true {
                    Spacer()
                    Button("Done") { recapFocused = false }
                        .font(.headline)
                        .foregroundStyle(Color.pomoMint)
                        .buttonStyle(.plain)
                }
            }
            TextEditor(text: $recap)
                .focused($recapFocused)
                .frame(minHeight: 64)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.white.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(.white.opacity(0.25), lineWidth: 1)
                        )
                )
                .foregroundStyle(.white)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if recap.isEmpty {
                        Text("Describe what you accomplished\u{2026}")
                            .foregroundStyle(.white.opacity(0.35))
                            .padding(.top, 20)
                            .padding(.leading, 16)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    @ViewBuilder
    private var followUpSections: some View {
        // Where I left off / next step (optional)
        nextStepSection
        // Commitments ("I'm tasked to…")
        CommitmentQuickAddView(store: vm.sessionStore, draft: $commitmentDraft, onDark: true)
        // Calendar event title
        calendarTitleSection
    }

    private var breakLengthSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Break Length", systemImage: "cup.and.saucer")
                .font(.headline)
                .foregroundStyle(.white)
            Picker("Break Length", selection: $selectedBreakMinutes) {
                ForEach(breakOptions, id: \.minutes) { opt in
                    Text(opt.label).tag(opt.minutes)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(.white.opacity(0.15))
            )
            .accentColor(.white)
        }
    }

    private var actionButtons: some View {
        VStack(spacing: 12) {
            Button {
                recapFocused = false
                vm.startBreak(
                    recap: recap,
                    breakMinutes: selectedBreakMinutes,
                    calendarTitle: calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                    intentionAchieved: intentionAchieved,
                    interruptionReason: interruptionReason,
                    nextStep: nextStep.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            } label: {
                Label(
                    selectedBreakMinutes == 0 ? "Done for Now" : "Start Break",
                    systemImage: selectedBreakMinutes == 0 ? "checkmark" : "play.fill"
                )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.pomoMint)
            .cornerRadius(14)
            .disabled(recap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button {
                vm.requestFiveMoreMinutes()
            } label: {
                Label("5 More Minutes", systemImage: "plus.circle")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
        }
    }

    private var intentionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Your Intention", systemImage: "target")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))

            Text(vm.currentIntention)
                .font(.body)
                .foregroundStyle(.white)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.white.opacity(0.1))
                )

            Button {
                intentionAchieved.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: intentionAchieved ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(intentionAchieved ? Color.pomoMint : .white.opacity(0.5))
                    Text(intentionAchieved ? "Intention achieved!" : "Mark as achieved")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var interruptionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("What pulled you away?", systemImage: "bolt.horizontal")
                .font(.headline)
                .foregroundStyle(.white)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 96), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(interruptionOptions, id: \.self) { option in
                    let selected = interruptionChoice == option
                    Button {
                        interruptionChoice = selected ? nil : option
                    } label: {
                        Text(option)
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(selected ? Color.pomoMint : .white.opacity(0.12))
                            )
                            .foregroundStyle(selected ? Color.black : .white)
                    }
                    .buttonStyle(.plain)
                }
            }

            // The note only appears once a reason is chosen, to save space.
            if interruptionChoice != nil {
                TextField("", text: $interruptionNote, prompt: Text("Add a note (optional)").foregroundStyle(.white.opacity(0.5)))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(.white.opacity(0.1))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(.white.opacity(0.2), lineWidth: 1)
                            )
                    )
                    .foregroundStyle(.white)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: interruptionChoice)
    }

    private var nextStepSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Where I left off / next step", systemImage: "arrow.turn.down.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))

            TextField("", text: $nextStep, prompt: Text("Optional — one line").foregroundStyle(.white.opacity(0.5)))
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.white.opacity(0.1))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(.white.opacity(0.2), lineWidth: 1)
                        )
                )
                .foregroundStyle(.white)

            // Optional suggestion; nothing is filled in until it's tapped.
            if let suggestion = suggester.suggestions.nextStep,
               suggestion != nextStep.trimmingCharacters(in: .whitespacesAndNewlines) {
                suggestionChip(suggestion) { nextStep = suggestion }
            }
        }
    }

    /// A tappable on-device suggestion, in the recap screen's dark style.
    private func suggestionChip(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color.pomoMint)
                Text(text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Text("Use")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.pomoMint)
            }
            .font(.subheadline)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.pomoMint.opacity(0.15))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.pomoMint.opacity(0.4), lineWidth: 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Suggestion: \(text)")
        .accessibilityHint("Uses this suggestion")
        .transition(.opacity)
    }

    private var calendarTitleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Collapsed by default: most people keep the suggested title.
            Button {
                editingCalendarTitle.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "calendar.badge.plus")
                    Text("Calendar title: \(calendarTitle)")
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: editingCalendarTitle ? "chevron.up" : "pencil")
                        .font(.caption)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if editingCalendarTitle {
                TextField("", text: $calendarTitle)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(.white.opacity(0.1))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(.white.opacity(0.2), lineWidth: 1)
                            )
                    )
                    .foregroundStyle(.white)
                    .transition(.opacity)
            }

            // Optional suggestion; the title is only changed when it's tapped.
            if let suggestion = suggester.suggestions.calendarTitle,
               suggestion != calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines) {
                suggestionChip(suggestion) { calendarTitle = suggestion }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: editingCalendarTitle)
        .animation(.easeInOut(duration: 0.2), value: suggester.suggestions)
    }

    // MARK: - Helpers

    /// Asks for the keyboard again once the rebuilt editor is on screen.
    private func refocusRecap() {
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            recapFocused = true
        }
    }

    /// The chosen quick-tap reason plus any note, e.g. "Meeting — client call".
    /// Empty when the session wasn't ended early or nothing was entered.
    private var interruptionReason: String {
        // The note field is hidden until a chip is chosen, so ignore a stale note.
        guard vm.endedEarly, interruptionChoice != nil else { return "" }
        let note = interruptionNote.trimmingCharacters(in: .whitespacesAndNewlines)
        return [interruptionChoice, note.isEmpty ? nil : note]
            .compactMap { $0 }
            .joined(separator: " — ")
    }

    private var defaultCalendarTitle: String {
        "Pomodoro Focus Session \(vm.sessionCount)"
    }
}

#Preview {
    BreakTransitionView()
        .environmentObject(TimerViewModel())
}
