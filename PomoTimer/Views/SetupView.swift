import SwiftUI
import UniformTypeIdentifiers

/// Phase 1 — Choose focus duration, set an optional intention, and kick off a session.
/// Mirrors phase_setup in PomoTimerSD.zsh.
struct SetupView: View {

    @EnvironmentObject var vm: TimerViewModel
    @EnvironmentObject var store: SessionStore
    @Environment(\.displayFold) private var fold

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
    /// How many times the current announcement has been shown.
    @AppStorage("whatsNewShownCount") private var whatsNewShownCount = 0
    @State private var showSettingsTip = false
    @State private var settingsTipText = SetupView.firstLaunchTipText
    /// Gear for the first-launch (Settings) tip; megaphone for "What's new".
    @State private var settingsTipSymbol = "gearshape.fill"

    private static let firstLaunchTipText = "Set where your recaps and calendar files are saved"

    /// Bump this only when an update adds something worth announcing, not on
    /// every build. Existing users then see the settings tip, with
    /// `whatsNewTipText`, on up to `whatsNewMaxShows` Setup screens (fewer if
    /// they tap it); new installs see the first-launch tip instead.
    static let whatsNewID = "continuity-2026-12.3"
    private static let whatsNewMaxShows = 3
    private static let whatsNewTipText =
        "New: task suggestions, daily notes, Shortcuts and a morning briefing. Tap to set them up"
    /// Whether the Resume card lists every open commitment or just the first few.
    @State private var showAllCommitments = false
    /// Same collapse behavior for the parked list.
    @State private var showAllParked = false
    /// Open tasks from Reminders / Markdown, if the user turned those on.
    @State private var suggestionStore = TaskSuggestionStore()
    @State private var showAllSuggestions = false
    /// Suggestion threads (parent tasks) whose subtasks are expanded.
    @State private var expandedThreads: Set<String> = []
    /// True while there is more content below the visible part of the scroll view.
    @State private var hasMoreBelow = false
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
        Group {
            if let fold {
                // Tapping something in the lists fills in the intention across the fold.
                FoldSplit(fold: fold) {
                    FoldPane(spacing: 22) {
                        tipAndHeader
                        durationSection
                        intentionField
                    }
                } second: {
                    scrollingList(spacing: 16) { workLists }
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            startButton
                                .padding(.horizontal, 24)
                                .padding(.vertical, 12)
                                .frame(maxWidth: 520)
                        }
                }
            } else {
                scrollingList(spacing: 22) {
                    tipAndHeader
                    durationSection

                    #if os(macOS)
                    HyperFocusSection()
                        .padding(.horizontal, 4)
                    #endif

                    workLists
                }
                // Pinned outside the scroll view, so starting a session never needs scrolling.
                .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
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
            #if DEBUG
            if ScreenshotMode.scene == .week {
                Task {
                    while store.sessions.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                    showHistory = true
                }
            }
            #endif
            #if os(macOS)
            // Defer a tick so the window exists on cold launch.
            Task { @MainActor in MacWindowManager.shared.ensureSetupSize() }
            #endif
            if !hasSeenSettingsTip {
                // Brand-new install: nothing is "new" to them yet.
                settingsTipText = Self.firstLaunchTipText
                settingsTipSymbol = "gearshape.fill"
                lastSeenWhatsNewID = Self.whatsNewID
                withAnimation(.easeOut(duration: 0.4).delay(0.6)) {
                    showSettingsTip = true
                }
            } else if lastSeenWhatsNewID != Self.whatsNewID {
                // Existing user after an update. Not marked seen right away:
                // the window may not have been in front the first time. It
                // stops after a few showings, or as soon as it's tapped.
                settingsTipText = Self.whatsNewTipText
                settingsTipSymbol = "megaphone.fill"
                whatsNewShownCount += 1
                if whatsNewShownCount >= Self.whatsNewMaxShows {
                    lastSeenWhatsNewID = Self.whatsNewID
                    whatsNewShownCount = 0
                }
                withAnimation(.easeOut(duration: 0.4).delay(0.6)) {
                    showSettingsTip = true
                }
            }
        }
    }

    // MARK: - Pieces shared by the single-column and folded layouts

    private func scrollingList<Content: View>(
        spacing: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        let content = content()
        return GeometryReader { proxy in
        ScrollViewReader { scroller in
        ScrollView {
            VStack(spacing: spacing) {
                Spacer(minLength: 0)

                content

                Spacer(minLength: 0)

                // Target for the "More" hint's scroll-to-end.
                Color.clear.frame(height: 1).id(Self.bottomID)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .frame(minHeight: proxy.size.height)
        }
        .modifier(MoreBelowDetector(hasMore: $hasMoreBelow))
        // Scroll bars that hide themselves give no clue that there is more:
        // fade the bottom edge and offer a "More" button until the end is reached.
        .overlay(alignment: .bottom) {
            if hasMoreBelow { moreHint(scroller) }
        }
        }
        }
    }

    @ViewBuilder
    private var tipAndHeader: some View {
        // Announcement row at the very top, above the logo, so a longer
        // message never overlaps it.
        if showSettingsTip {
            settingsTipBubble
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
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
            Button {
                dismissTip()
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 8)
    }

    private var durationSection: some View {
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
    }

    /// Everything to pick work from: briefing, Resume, suggestions and history.
    @ViewBuilder
    private var workLists: some View {
        // Resume card — where the last session left off
        // Shows the last session's resume lines (until dismissed) plus
        // any open commitments (until checked off).
        let resume = visibleResume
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
        // First run: explain the folder; its button is in the pinned bar.
        if !store.hasConfiguredStorage {
            folderRequiredPrompt
        }
        // Suggestions from Reminders / Markdown. The Intention field and
        // Start button they feed live in the pinned bar below.
        suggestionList
            .padding(.horizontal, 4)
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
    }

    // MARK: - Task suggestions

    /// Open tasks from Reminders / Markdown. Tapping one copies it into the
    /// Intention field; nothing is written back to the source app. A task with
    /// open subtasks (Markdown nesting) is a thread: its subtasks expand under
    /// it, and picking one keeps the parent for context. Empty (and invisible)
    /// unless a source is enabled in Settings.
    @ViewBuilder
    private var suggestionList: some View {
        let threads = visibleThreads
        if !threads.isEmpty {
            let shown = showAllSuggestions
                ? threads
                : Array(threads.prefix(collapsedCommitmentCount))
            let hiddenCount = threads.count - shown.count
            VStack(alignment: .leading, spacing: 0) {
                Text("Suggestions")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                ForEach(shown) { thread in
                    threadRow(thread)
                }
                if threads.count > collapsedCommitmentCount {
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

    /// Threads minus whatever is already typed in the Intention field.
    private var visibleThreads: [SuggestionThread] {
        let current = ParkedItem.normalized(intention)
        return suggestionStore.threads.compactMap { thread in
            var t = thread
            if let pick = t.pickable, ParkedItem.normalized(pick.text) == current { t.pickable = nil }
            t.children.removeAll { ParkedItem.normalized($0.intentionText) == current }
            return (t.pickable == nil && t.children.isEmpty) ? nil : t
        }
    }

    private func threadRow(_ thread: SuggestionThread) -> some View {
        let isExpanded = expandedThreads.contains(thread.id)
        let hasChildren = !thread.children.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                Button {
                    // A parent that is itself open can be picked; a finished
                    // one only groups its subtasks, so tapping it expands them.
                    if let pick = thread.pickable {
                        intention = pick.text
                    } else if hasChildren {
                        toggleThread(thread.id)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(thread.title)
                            .font(.subheadline.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(threadCaption(thread))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(thread.title)
                .accessibilityHint(thread.pickable != nil
                    ? "Uses this as your intention" : "Shows its subtasks")

                if hasChildren {
                    Button {
                        toggleThread(thread.id)
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? "Hide subtasks" : "Show subtasks")
                }
            }

            if isExpanded {
                ForEach(thread.children) { child in
                    Button {
                        intention = child.intentionText
                    } label: {
                        Text(child.text)
                            .font(.subheadline)
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(Color.pomoIndigo)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.leading, 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(thread.title): \(child.text)")
                    .accessibilityHint("Uses this as your intention")
                }
            }
        }
    }

    private func toggleThread(_ id: String) {
        withAnimation {
            if expandedThreads.contains(id) { expandedThreads.remove(id) } else { expandedThreads.insert(id) }
        }
    }

    /// "Daily Priorities · Thursday, Dec 3 · 2 subtasks"
    private func threadCaption(_ thread: SuggestionThread) -> String {
        var parts = [thread.source]
        if let section = thread.section { parts.append(section) }
        let count = thread.children.count
        if count > 0 { parts.append("\(count) subtask\(count == 1 ? "" : "s")") }
        return parts.joined(separator: " \u{00B7} ")
    }

    // MARK: - Pinned bar and scroll hint

    private static let bottomID = "setupBottom"

    /// The Resume card the user hasn't dismissed.
    private var visibleResume: ResumeItem? {
        store.resumeItem.flatMap { $0.id == dismissedResumeID ? nil : $0 }
    }

    /// Intention field and the Start button, pinned to the bottom edge.
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            intentionField
            startButton
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var intentionField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Intention", systemImage: "target")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("What will you focus on? (optional)", text: $intention)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var startButton: some View {
        if store.hasConfiguredStorage {
            Button {
                // Park the Resume item if this is a different task,
                // or pick up a parked one, before the session starts.
                store.handleSessionStart(intention: intention, resume: visibleResume)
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
            folderChooseButton
        }
    }

    /// A fade over the bottom edge plus a "More" button, shown while there is
    /// content below the fold. Tapping it scrolls to the end.
    private func moreHint(_ scroller: ScrollViewProxy) -> some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [Color.pomoBackground.opacity(0), Color.pomoBackground],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 56)
            .allowsHitTesting(false)

            Button {
                withAnimation { scroller.scrollTo(Self.bottomID, anchor: .bottom) }
            } label: {
                Label("More", systemImage: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.thinMaterial, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Scroll to see more")
        }
        .transition(.opacity)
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

            // Leads the card: what was entered on the last summary screen.
            // Works like "You're tasked to": the circle checks an item off,
            // tapping its text uses it as the intention.
            if let note, !note.items.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Don\u{2019}t forget")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)
                    ForEach(note.items, id: \.self) { tomorrowItemRow($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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

    /// One "Don't forget" item. Same behavior as a commitment: the circle
    /// checks it off, tapping the text copies it into the intention field.
    private func tomorrowItemRow(_ text: String) -> some View {
        HStack(alignment: .center, spacing: 0) {
            Button {
                withAnimation { store.removeTomorrowItem(text) }
            } label: {
                Image(systemName: "circle")
                    .foregroundStyle(Color.pomoIndigo)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mark done: \(text)")

            Button {
                intention = text
            } label: {
                Text(text)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(text)
            .accessibilityHint("Uses this as your intention")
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
                Image(systemName: settingsTipSymbol)
                    .font(.caption.bold())
                Text(settingsTipText)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.pomoIndigo, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
    }

    private func dismissTip() {
        withAnimation { showSettingsTip = false }
        hasSeenSettingsTip = true
        // Tapping it (or the gear) counts as having seen any announcement.
        lastSeenWhatsNewID = Self.whatsNewID
        whatsNewShownCount = 0
    }

    // MARK: - Folder-required prompt

    /// The explanation, shown in the scrolling content; the button that acts
    /// on it is in the pinned bar (`folderChooseButton`).
    private var folderRequiredPrompt: some View {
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
        .padding(16)
        .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 4)
    }

    private var folderChooseButton: some View {
        Button {
            showFolderPicker = true
        } label: {
            Label("Choose Folder\u{2026}", systemImage: "folder")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(Color.pomoIndigo)
        .cornerRadius(14)
    }
}

/// Reports whether a scroll view has content below its visible part. Uses the
/// iOS 18 / macOS 15 scroll-geometry API; on earlier systems it does nothing,
/// and `hasMore` stays false (the pinned Start bar still means no scrolling is
/// needed to begin).
private struct MoreBelowDetector: ViewModifier {
    @Binding var hasMore: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            // `visibleRect` already includes the safe-area insets (the container
            // size does not), so compare its bottom edge with the content's.
            content.onScrollGeometryChange(for: Bool.self) { geometry in
                let contentBottom = geometry.contentSize.height + geometry.contentInsets.bottom
                return geometry.visibleRect.maxY < contentBottom - 24
            } action: { _, more in
                withAnimation(.easeInOut(duration: 0.2)) { hasMore = more }
            }
        } else {
            content
        }
    }
}

#Preview {
    SetupView()
        .environmentObject(TimerViewModel())
        .environmentObject(SessionStore())
}
