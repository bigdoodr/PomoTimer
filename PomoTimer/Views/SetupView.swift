import SwiftUI
import UniformTypeIdentifiers

/// Phase 1 — Choose focus duration, set an optional intention, and kick off a session.
/// Mirrors phase_setup in PomoTimerSD.zsh.
struct SetupView: View {

    @EnvironmentObject var vm: TimerViewModel
    @EnvironmentObject var store: SessionStore

    @State private var selectedMinutes: Int = 25
    @State private var intention: String = ""
    @State private var showHistory = false
    @State private var showSettings = false
    @State private var showFolderPicker = false
    /// ID of the Resume card the user dismissed, so it stays hidden across launches.
    @AppStorage("dismissedResumeID") private var dismissedResumeID: String = ""
    @AppStorage("hasSeenSettingsTip") private var hasSeenSettingsTip = false
    /// The last feature announcement the user has been shown (see `whatsNewID`).
    @AppStorage("lastSeenWhatsNewID") private var lastSeenWhatsNewID = ""
    @State private var showSettingsTip = false
    @State private var settingsTipText = SetupView.firstLaunchTipText

    private static let firstLaunchTipText = "Set where your recaps and calendar files are saved"

    /// Bump this only when an update adds something worth announcing, not on
    /// every build. Existing users then see the settings tip once, with
    /// `whatsNewTipText`; new installs see the first-launch tip instead.
    private static let whatsNewID = "continuity-2026-12"
    private static let whatsNewTipText =
        "New: task suggestions, daily notes, Shortcuts and a morning briefing. Tap to set them up"
    /// Whether the Resume card lists every open commitment or just the first few.
    @State private var showAllCommitments = false
    /// Same collapse behavior for the parked list.
    @State private var showAllParked = false
    /// Open tasks from Reminders / Markdown, if the user turned those on.
    @State private var suggestionStore = TaskSuggestionStore()
    @State private var showAllSuggestions = false
    /// On-device morning briefing; stays nil unless enabled and available.
    @State private var briefingService = BriefingService()

    /// Open commitments shown before the rest collapse behind "N more".
    private let collapsedCommitmentCount = 3

    private let durationOptions: [(label: String, minutes: Int)] = [
        ("15 min",              15),
        ("20 min",              20),
        ("25 min — Classic",    25),
        ("30 min",              30),
        ("45 min",              45),
        ("50 min",              50),
        ("60 min",              60),
    ]

    var body: some View {
        GeometryReader { proxy in
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 0)

                // Header
                ZStack(alignment: .topTrailing) {
                    VStack(spacing: 8) {
                        Image(systemName: "timer")
                            .font(.system(size: 52, weight: .light))
                            .foregroundStyle(Color.pomoIndigo)

                        Text("PomoLedger")
                            .font(.largeTitle.bold())

                        Text("Ready to focus?")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .trailing, spacing: 6) {
                        Button {
                            dismissTip()
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        if showSettingsTip {
                            settingsTipBubble
                                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .topTrailing)))
                        }
                    }
                }
                .padding(.top, 8)

                // Duration picker
                VStack(alignment: .leading, spacing: 12) {
                    Label("Focus Duration", systemImage: "clock")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    Picker("Focus Duration", selection: $selectedMinutes) {
                        ForEach(durationOptions, id: \.minutes) { opt in
                            Text(opt.label).tag(opt.minutes)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal, 4)

                // Resume card — where the last session left off
                // Shows the last session's resume lines (until dismissed) plus
                // any open commitments (until checked off).
                let resume = store.resumeItem.flatMap { $0.id == dismissedResumeID ? nil : $0 }
                if let briefing = briefingService.briefing {
                    briefingCard(briefing)
                }
                if resume != nil || !store.openCommitments.isEmpty
                    || !store.parkedItems.isEmpty || store.tomorrowNote != nil {
                    resumeCard(
                        resume,
                        commitments: store.openCommitments,
                        parked: store.parkedItems,
                        note: store.tomorrowNote
                    )
                }

                // Intention (optional)
                VStack(alignment: .leading, spacing: 12) {
                    Label("Intention", systemImage: "target")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    TextField("What will you focus on? (optional)", text: $intention)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))

                    suggestionList
                }
                .padding(.horizontal, 4)

                // CTA
                if store.hasConfiguredStorage {
                    Button {
                        // Park the Resume item if this is a different task,
                        // or pick up a parked one, before the session starts.
                        store.handleSessionStart(intention: intention, resume: resume)
                        vm.beginFocusSession(
                            focusMinutes: selectedMinutes,
                            intention: intention.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                    } label: {
                        Label("Start Focusing", systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.pomoIndigo)
                    .cornerRadius(14)
                } else {
                    folderRequiredPrompt
                }

                // Subtle history link
                if !store.sessions.isEmpty {
                    Button {
                        showHistory = true
                    } label: {
                        Label(
                            "\(store.sessions.count) session\(store.sessions.count == 1 ? "" : "s") recorded",
                            systemImage: "clock.arrow.circlepath"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .frame(minHeight: proxy.size.height)
        }
        }
        .sheet(isPresented: $showHistory) {
            SessionHistoryView()
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            // Sources may have been turned on/off or re-pointed in Settings.
            Task { await suggestionStore.refresh(store: store) }
            Task { await briefingService.refresh(store: store) }
        }) {
            SettingsView()
        }
        // Read enabled sources each time Setup appears; never prompts. Keyed
        // on the session count so they re-run once the recaps finish loading.
        .task(id: store.sessions.count) { await suggestionStore.refresh(store: store) }
        .task(id: store.sessions.count) { await briefingService.refresh(store: store) }
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            store.resetJSONDirectoryCache()
            SessionStore.saveBookmark(
                for: url,
                pathKey: SessionStore.customJSONDirectoryKey,
                bookmarkKey: SessionStore.customJSONBookmarkKey
            )
            Task { await store.load() }
        }
        .onAppear {
            #if os(macOS)
            // Defer a tick so the window exists on cold launch.
            Task { @MainActor in MacWindowManager.shared.ensureSetupSize() }
            #endif
            if !hasSeenSettingsTip {
                // Brand-new install: nothing is "new" to them yet.
                settingsTipText = Self.firstLaunchTipText
                lastSeenWhatsNewID = Self.whatsNewID
                withAnimation(.easeOut(duration: 0.4).delay(0.6)) {
                    showSettingsTip = true
                }
            } else if lastSeenWhatsNewID != Self.whatsNewID {
                // Existing user after an update: announce once, then never
                // again, even if they ignore it.
                settingsTipText = Self.whatsNewTipText
                lastSeenWhatsNewID = Self.whatsNewID
                withAnimation(.easeOut(duration: 0.4).delay(0.6)) {
                    showSettingsTip = true
                }
            }
        }
    }

    // MARK: - Task suggestions

    /// Open tasks from Reminders / Markdown, shown under the Intention field.
    /// Tapping one copies it into the field; nothing is written back to the
    /// source app. Empty (and invisible) unless a source is enabled in Settings.
    @ViewBuilder
    private var suggestionList: some View {
        let current = ParkedItem.normalized(intention)
        let available = suggestionStore.suggestions.filter {
            ParkedItem.normalized($0.text) != current
        }
        if !available.isEmpty {
            let visible = showAllSuggestions
                ? available
                : Array(available.prefix(collapsedCommitmentCount))
            let hiddenCount = available.count - visible.count
            VStack(alignment: .leading, spacing: 0) {
                Text("Suggestions")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                ForEach(visible) { suggestion in
                    Button {
                        intention = suggestion.text
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestion.text)
                                .font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(suggestion.source)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(suggestion.text)
                    .accessibilityHint("Uses this as your intention")
                }
                if available.count > collapsedCommitmentCount {
                    Button {
                        withAnimation { showAllSuggestions.toggle() }
                    } label: {
                        Text(showAllSuggestions ? "Show less" : "\(hiddenCount) more")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.pomoIndigo)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Briefing card

    /// The on-device Apple Intelligence summary, with its own card so the
    /// Resume card stays compact. Present only when the user turned it on and
    /// the model is available. Intentions it found for unfinished work are
    /// tappable, minus anything already shown in the Resume card.
    private func briefingCard(_ briefing: BriefingResult) -> some View {
        let intentions = BriefingService.visibleIntentions(
            for: briefing, store: store, currentIntention: intention
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Briefing", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation { briefingService.dismiss() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss briefing")
            }

            Text(briefing.summary)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)

            if !intentions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Possible intentions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)
                    ForEach(intentions, id: \.self) { text in
                        Button {
                            intention = text
                        } label: {
                            Text(text)
                                .font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.leading)
                                .foregroundStyle(Color.pomoIndigo)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Uses this as your intention")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 4)
    }

    // MARK: - Resume card

    /// `item` is the last session's resume info (nil once dismissed); the X
    /// dismisses only that part. `commitments` are open items that stay until
    /// the user checks them off, so a dismissed card never hides a promise.
    private func resumeCard(
        _ item: ResumeItem?, commitments: [Commitment], parked: [ParkedItem],
        note: TomorrowNote?
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Resume", systemImage: "arrow.uturn.forward")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                if let item {
                    Button {
                        withAnimation { dismissedResumeID = item.id }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss where you left off")
                }
            }

            // Leads the card: the note left on the last summary screen.
            if let note {
                HStack(alignment: .center, spacing: 0) {
                    resumeLine(title: "Don\u{2019}t forget", text: note.text)
                    Button {
                        withAnimation { store.clearTomorrowNote() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss note: \(note.text)")
                }
            }

            if let item {
                if !item.nextStep.isEmpty {
                    resumeLine(title: "Where you left off", text: item.nextStep)
                }
                if !item.unfinishedIntention.isEmpty {
                    resumeLine(title: "Unfinished intention", text: item.unfinishedIntention)
                }
            }

            if !commitments.isEmpty {
                let visible = showAllCommitments
                    ? commitments
                    : Array(commitments.prefix(collapsedCommitmentCount))
                let hiddenCount = commitments.count - visible.count
                VStack(alignment: .leading, spacing: 0) {
                    Text("You\u{2019}re tasked to")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)
                    ForEach(visible) { commitment in
                        commitmentRow(commitment)
                    }
                    if commitments.count > collapsedCommitmentCount {
                        Button {
                            withAnimation { showAllCommitments.toggle() }
                        } label: {
                            Text(showAllCommitments ? "Show less" : "\(hiddenCount) more")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.pomoIndigo)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !parked.isEmpty {
                let visible = showAllParked
                    ? parked
                    : Array(parked.prefix(collapsedCommitmentCount))
                let hiddenCount = parked.count - visible.count
                VStack(alignment: .leading, spacing: 0) {
                    Text("Parked for later")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)
                    ForEach(visible) { parkedRow($0) }
                    if parked.count > collapsedCommitmentCount {
                        Button {
                            withAnimation { showAllParked.toggle() }
                        } label: {
                            Text(showAllParked ? "Show less" : "\(hiddenCount) more")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.pomoIndigo)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let item, !item.pickUpText.isEmpty {
                Button {
                    intention = item.pickUpText
                } label: {
                    Label("Pick up here", systemImage: "arrow.down.to.line")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(Color.pomoIndigo)
            }
        }
        .padding(14)
        .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 4)
        .animation(.easeInOut(duration: 0.2), value: commitments)
        .animation(.easeInOut(duration: 0.2), value: parked)
    }

    /// One parked thread. Tapping the text resumes it (copies it into the
    /// intention field; starting the session removes it from the list); the
    /// X discards it. Both targets are padded to 44 pt.
    private func parkedRow(_ item: ParkedItem) -> some View {
        HStack(alignment: .center, spacing: 0) {
            Button {
                intention = item.pickUpText
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.pickUpText)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    // Show the intention underneath when the next step leads.
                    if !item.nextStep.isEmpty && !item.intention.isEmpty {
                        Text(item.intention)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.pickUpText)
            .accessibilityHint("Uses this as your intention")

            Button {
                store.removeParked(id: item.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove parked item: \(item.pickUpText)")
        }
    }

    /// One open commitment. Only the checkbox completes it; tapping the text
    /// copies it into the intention field, like "Pick up here". Both targets
    /// are padded to the 44 pt minimum.
    private func commitmentRow(_ commitment: Commitment) -> some View {
        HStack(alignment: .center, spacing: 0) {
            Button {
                store.completeCommitment(id: commitment.id)
            } label: {
                Image(systemName: "circle")
                    .foregroundStyle(Color.pomoIndigo)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mark done: \(commitment.text)")

            Button {
                intention = commitment.text
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(commitment.text)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !commitment.person.isEmpty {
                        Text(commitment.person)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(commitment.text)
            .accessibilityHint("Uses this as your intention")
        }
    }

    private func resumeLine(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - First-launch settings tip

    private var settingsTipBubble: some View {
        Button {
            dismissTip()
            showSettings = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right")
                    .font(.caption.bold())
                Text(settingsTipText)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.pomoIndigo, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        // Keep a longer message from running under the title.
        .frame(maxWidth: 240, alignment: .trailing)
    }

    private func dismissTip() {
        withAnimation { showSettingsTip = false }
        hasSeenSettingsTip = true
    }

    // MARK: - Folder-required prompt

    private var folderRequiredPrompt: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.title3)
                    .foregroundStyle(Color.pomoIndigo)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose where to save your recaps")
                        .font(.subheadline.weight(.semibold))
                    Text("PomoLedger needs a folder to store recaps.json and calendar files before you start.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            Button {
                showFolderPicker = true
            } label: {
                Label("Choose Folder\u{2026}", systemImage: "folder")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.pomoIndigo)
            .cornerRadius(14)
        }
        .padding(16)
        .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 14))
    }
}

#Preview {
    SetupView()
        .environmentObject(TimerViewModel())
        .environmentObject(SessionStore())
}
