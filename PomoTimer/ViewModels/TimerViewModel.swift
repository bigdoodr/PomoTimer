import SwiftUI
import Combine

// MARK: - Phase enum

/// The full session state machine, mirroring the zsh script's phase_* functions.
enum AppPhase: Equatable {
    case setup              // phase_setup: pick focus duration
    case focus              // phase_focus: countdown running
    case breakTransition    // phase_break_transition: recap + break picker
    case takingBreak        // phase_break: break countdown
    case continuePrompt     // phase_continue: start another or quit
    case summary            // show_summary: final stats screen
}

// MARK: - TimerViewModel

@MainActor
final class TimerViewModel: ObservableObject {

    // MARK: Published state (drives all views)
    @Published var phase: AppPhase = .setup
    @Published var focusMinutes: Int = 25
    @Published var breakMinutes: Int = 5
    @Published var secondsRemaining: Int = 0
    @Published var sessionCount: Int = 0
    @Published var totalFocusMinutesToday: Int = 0
    @Published var completedSessions: [PomodoroSession] = []
    /// The intention the user typed when starting the current focus session.
    @Published var currentIntention: String = ""
    /// True when the focus session that just finished was ended by the user
    /// before the timer ran out. "5 More Minutes" doesn't set it; the flag is
    /// re-evaluated each time the focus countdown ends.
    @Published private(set) var endedEarly: Bool = false

    // MARK: Internal session state
    private(set) var sessionStartDate: Date?
    private(set) var sessionEndDate: Date?
    /// True when the user requested "5 more minutes" — preserves SESSION_START
    private(set) var isContinuingSession: Bool = false

    // MARK: Services
    let sessionStore: SessionStore
    let notificationService = NotificationService.shared
    let calendarService: CalendarService

    // MARK: Timer internals
    private var timerCancellable: AnyCancellable?
    /// The Date at which the current timer should reach zero
    private var timerTarget: Date?
    /// Action to run when the current timer reaches zero.
    private var timerExpiry: (() -> Void)?
    /// The target of the timer that most recently expired. Lets the expiry
    /// handler record the planned end time even when the tick arrives late
    /// (e.g. the app was suspended or throttled past the deadline).
    private var expiredTimerTarget: Date?
    #if os(macOS)
    /// Held while a countdown runs so App Nap can't throttle the 1-second
    /// timer when the window is hidden or on another desktop.
    private var activityToken: NSObjectProtocol?
    #endif

    // MARK: - Init

    init() {
        self.sessionStore = SessionStore.shared
        self.calendarService = CalendarService.shared
        // Give the notification service the dependencies it needs to finalize
        // a recap entered from a notification — possibly at cold launch.
        notificationService.configure(
            sessionStore: sessionStore,
            calendarService: calendarService
        )
        Task { await sessionStore.load() }
    }

    // MARK: - Setup phase

    /// Called when the user taps "Start Focusing" from SetupView.
    func beginFocusSession(focusMinutes: Int, intention: String = "") {
        self.focusMinutes = focusMinutes
        sessionCount += 1
        PendingBreak.clear()   // a new focus run supersedes any earlier break

        if !isContinuingSession {
            sessionStartDate = Date()
            // Only update the intention when starting a fresh session, not
            // when the user taps "5 More Minutes" (which continues the same one).
            currentIntention = intention
        }

        scheduleTimer(seconds: focusMinutes * 60) { [weak self] in
            self?.focusTimerExpired()
        }
        notificationService.scheduleFocusComplete(
            in: TimeInterval(focusMinutes * 60),
            sessionNumber: sessionCount,
            startEpoch: (sessionStartDate ?? Date()).timeIntervalSince1970
        )
        LiveActivityManager.shared.start(
            isBreak: false,
            sessionNumber: sessionCount,
            start: Date(),
            end: Date().addingTimeInterval(TimeInterval(focusMinutes * 60))
        )
        savePendingSession(end: Date().addingTimeInterval(TimeInterval(focusMinutes * 60)))
        phase = .focus
        #if os(macOS)
        HyperFocusManager.shared.begin()
        #endif
    }

    // MARK: - Pending session (recover a recap after the app was killed)

    private func savePendingSession(end: Date) {
        #if os(iOS)
        PendingSession(
            startEpoch: (sessionStartDate ?? Date()).timeIntervalSince1970,
            endEpoch: end.timeIntervalSince1970,
            sessionNumber: sessionCount,
            intention: currentIntention
        ).save()
        #endif
    }

    /// iOS cold launch: if a focus session ended while the app wasn't running
    /// and its recap was never saved, reopen on the recap screen.
    func restorePendingSessionIfNeeded() {
        #if os(iOS)
        guard phase == .setup, let pending = PendingSession.load() else { return }
        let end = Date(timeIntervalSince1970: pending.endEpoch)
        let age = Date().timeIntervalSince(end)
        // Not finished yet (nothing to recover), or too old to be useful.
        guard age >= 0 else { return }
        guard age <= PendingSession.maxAge,
              !sessionStore.sessions.contains(where: {
                  abs($0.startEpoch - pending.startEpoch) < 1
              }) else {
            PendingSession.clear()
            return
        }
        sessionStartDate = Date(timeIntervalSince1970: pending.startEpoch)
        sessionEndDate = end
        sessionCount = pending.sessionNumber
        currentIntention = pending.intention
        isContinuingSession = false
        endedEarly = false
        phase = .breakTransition
        showBlur()
        // The recap is handled here now; drop the delivered notification so a
        // leftover copy (with its own reply field) can't record it again.
        notificationService.clearFocusNotification()
        #endif
    }

    // MARK: - Focus phase

    /// User taps "End Session Early".
    func endFocusEarly() {
        cancelTimer()
        notificationService.cancelAll()
        LiveActivityManager.shared.end()
        sessionEndDate = Date()
        endedEarly = true
        savePendingSession(end: sessionEndDate ?? Date())
        // Set phase before showBlur so the SwiftUI update is enqueued before
        // any AppKit window management runs.
        phase = .breakTransition
        showBlur()
    }

    /// Called internally when the focus countdown reaches zero.
    private func focusTimerExpired() {
        #if os(iOS)
        // The app was suspended while the session ended, and a reply typed into
        // the notification already saved it (that clears the pending session).
        // Don't show the recap again: carry on with the break it started.
        if PendingSession.load() == nil {
            notificationService.clearFocusNotification()
            LiveActivityManager.shared.end()
            if !resumePendingBreakIfNeeded() { phase = .setup }
            return
        }
        #endif
        // Handled in-app — drop the actionable notification so the recap can't
        // also be logged from the notification (which would double-record it).
        notificationService.cancelAll()
        LiveActivityManager.shared.end()
        // Use the planned end, not "now": a late tick must not inflate the
        // recorded duration.
        sessionEndDate = expiredTimerTarget ?? Date()
        endedEarly = false
        savePendingSession(end: sessionEndDate ?? Date())
        // Set phase before showBlur so the SwiftUI update is enqueued before
        // any AppKit window management runs.
        phase = .breakTransition
        showBlur()
    }

    // MARK: - Break transition phase

    /// User taps "5 More Minutes" in BreakTransitionView.
    func requestFiveMoreMinutes() {
        // Preserve sessionStartDate and currentIntention; just tack on 5 more
        // minutes to same session.
        isContinuingSession = true
        sessionCount -= 1   // will be re-incremented in beginFocusSession
        hideBlur()
        // The old notification is for the session that just ended; the new
        // focus run schedules its own.
        notificationService.clearFocusNotification()
        beginFocusSession(focusMinutes: 5)
    }

    /// User fills in recap + picks break length, taps "Start Break".
    func startBreak(
        recap: String, breakMinutes: Int,
        calendarTitle: String = "", intentionAchieved: Bool = true,
        interruptionReason: String = "",
        nextStep: String = ""
    ) {
        self.breakMinutes = breakMinutes

        // Persist the completed session — unless a notification reply already
        // recorded it (possible when the recap was restored at launch).
        PendingSession.clear()
        notificationService.clearFocusNotification()
        if let start = sessionStartDate, let end = sessionEndDate,
           !sessionStore.sessions.contains(where: {
               abs($0.startEpoch - start.timeIntervalSince1970) < 1
           }) {
            let duration = max(1, Int(end.timeIntervalSince(start) / 60))
            let session = buildSession(
                start: start,
                end: end,
                duration: duration,
                breakMinutes: breakMinutes,
                recap: recap,
                intention: currentIntention,
                intentionAchieved: intentionAchieved,
                calendarTitle: calendarTitle,
                interruptionReason: interruptionReason,
                nextStep: nextStep
            )
            totalFocusMinutesToday += duration
            completedSessions.append(session)

            Task {
                await sessionStore.append(session)
                // Fire-and-forget calendar event creation
                _ = await calendarService.createEvent(for: session)
            }
        }

        isContinuingSession = false

        // "No Break; Done for Now" — the session is saved above; skip the break
        // entirely and go straight to the summary.
        if breakMinutes == 0 {
            hideBlur()
            endDay()
            return
        }

        scheduleTimer(seconds: breakMinutes * 60) { [weak self] in
            self?.breakTimerExpired()
        }
        notificationService.scheduleBreakComplete(in: TimeInterval(breakMinutes * 60))
        // Transition the same Live Activity from focus → break in place.
        LiveActivityManager.shared.start(
            isBreak: true,
            sessionNumber: sessionCount,
            start: Date(),
            end: Date().addingTimeInterval(TimeInterval(breakMinutes * 60))
        )
        // So reopening the app after it was closed can pick the break back up.
        PendingBreak(
            endEpoch: Date().addingTimeInterval(TimeInterval(breakMinutes * 60)).timeIntervalSince1970,
            minutes: breakMinutes,
            sessionNumber: sessionCount
        ).save()
        // Blur stays on during the break screen (already shown from transition)
        phase = .takingBreak
    }

    // MARK: - Break phase

    /// Shows a break that is still running — one started from a notification
    /// reply (which can't start a Live Activity), or from before the app was
    /// closed — with the time that's left, and starts its Live Activity now
    /// that the app is in the foreground. Returns false when there is nothing
    /// to resume (no break, or it already ended).
    @discardableResult
    func resumePendingBreakIfNeeded() -> Bool {
        #if os(iOS)
        guard let pending = PendingBreak.load() else { return false }
        let end = Date(timeIntervalSince1970: pending.endEpoch)
        let remaining = end.timeIntervalSinceNow
        guard remaining > 1 else {
            PendingBreak.clear()   // it ended while the app was away
            return false
        }
        // Don't interrupt a recap, summary, or a break that's already showing.
        guard phase == .setup || phase == .focus else { return false }

        cancelTimer()   // a stale focus countdown, if one was still ticking
        breakMinutes = pending.minutes
        sessionCount = pending.sessionNumber
        scheduleTimer(seconds: Int(remaining.rounded())) { [weak self] in
            self?.breakTimerExpired()
        }
        // The break-complete notification was scheduled when the break began.
        LiveActivityManager.shared.start(
            isBreak: true,
            sessionNumber: pending.sessionNumber,
            start: end.addingTimeInterval(-TimeInterval(pending.minutes * 60)),
            end: end
        )
        phase = .takingBreak
        return true
        #else
        return false
        #endif
    }

    /// User taps "Skip Break".
    func skipBreak() {
        PendingBreak.clear()
        cancelTimer()
        notificationService.cancelAll()
        LiveActivityManager.shared.end()
        hideBlur()
        phase = .continuePrompt
    }

    /// Called internally when the break countdown reaches zero.
    private func breakTimerExpired() {
        PendingBreak.clear()
        notificationService.cancelAll()
        LiveActivityManager.shared.end()
        hideBlur()
        phase = .continuePrompt
    }

    // MARK: - Continue prompt

    func startNextSession() {
        phase = .setup
    }

    // MARK: - Live Activity reconciliation

    /// Called whenever the app becomes active. If no countdown is genuinely
    /// running, clear any Live Activity left over from a finished session —
    /// including an orphan that completed while the app was suspended (whose
    /// in-memory reference is gone after a cold launch).
    func reconcileLiveActivityOnForeground() {
        switch phase {
        case .focus, .takingBreak:
            break   // a countdown is live — keep its Live Activity
        default:
            LiveActivityManager.shared.endAll()
        }
    }

    func endDay() {
        PendingBreak.clear()
        LiveActivityManager.shared.end()
        // Refresh today's Markdown note. A session saved just before this (the
        // "No Break" path) writes it again itself once its save completes.
        sessionStore.writeDailyNote()
        phase = .summary
        #if os(macOS)
        MacWindowManager.shared.growForSummary()
        #endif
    }

    // MARK: - Summary / reset

    func resetForNewDay() {
        cancelTimer()
        PendingSession.clear()
        PendingBreak.clear()
        LiveActivityManager.shared.end()
        sessionCount = 0
        totalFocusMinutesToday = 0
        sessionStartDate = nil
        sessionEndDate = nil
        isContinuingSession = false
        currentIntention = ""
        completedSessions = []
        phase = .setup
    }

    // MARK: - Computed helpers

    /// Minutes elapsed in the current session (start → end).
    var elapsedFocusMinutes: Int {
        guard let s = sessionStartDate, let e = sessionEndDate else { return 0 }
        return max(1, Int(e.timeIntervalSince(s) / 60))
    }

    /// Formatted countdown string, e.g. "24:07".
    var timerDisplay: String {
        let m = secondsRemaining / 60
        let s = secondsRemaining % 60
        return String(format: "%d:%02d", m, s)
    }

    /// Progress 0.0 → 1.0 for the current timer phase.
    var timerProgress: Double {
        let totalSeconds: Int
        if phase == .focus {
            totalSeconds = focusMinutes * 60
        } else {
            totalSeconds = breakMinutes * 60
        }
        guard totalSeconds > 0 else { return 0 }
        return 1.0 - Double(secondsRemaining) / Double(totalSeconds)
    }

    // MARK: - Private helpers

    /// Schedule a countdown timer. The `onExpiry` closure is called exactly
    /// once when the timer reaches zero; it is NOT called if `cancelTimer()`
    /// is invoked first (e.g. the user ends the session early). Storing the
    /// intended action here — rather than branching on `self.phase` inside the
    /// sink — prevents a class of bugs where the phase read inside the closure
    /// races against state changes triggered by UI interactions.
    private func scheduleTimer(seconds: Int, onExpiry: @escaping () -> Void) {
        cancelTimer()
        secondsRemaining = seconds
        timerTarget = Date().addingTimeInterval(TimeInterval(seconds))
        timerExpiry = onExpiry
        #if os(macOS)
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "PomoLedger countdown"
        )
        #endif
        timerCancellable = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.tick() }
    }

    /// Recomputes the countdown from `timerTarget` and fires the expiry
    /// action once it reaches zero.
    private func tick() {
        guard let target = timerTarget else { return }
        let remaining = max(0, Int(target.timeIntervalSinceNow.rounded()))
        secondsRemaining = remaining
        if remaining == 0 {
            let expiry = timerExpiry
            expiredTimerTarget = target
            cancelTimer()
            expiry?()
        }
    }

    /// Called when the app becomes active. If the deadline passed while ticks
    /// were suspended or throttled, run the expiry now instead of waiting.
    func catchUpTimerOnActivation() {
        tick()
    }

    private func cancelTimer() {
        timerCancellable?.cancel()
        timerCancellable = nil
        timerTarget = nil
        timerExpiry = nil
        #if os(macOS)
        if let activityToken {
            ProcessInfo.processInfo.endActivity(activityToken)
            self.activityToken = nil
        }
        #endif
    }

    private func buildSession(
        start: Date, end: Date,
        duration: Int, breakMinutes: Int, recap: String,
        intention: String = "",
        intentionAchieved: Bool = true,
        calendarTitle: String = "",
        interruptionReason: String = "",
        nextStep: String = ""
    ) -> PomodoroSession {
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"

        return PomodoroSession(
            sessionNumber: sessionCount,
            date: dateFmt.string(from: start),
            startTime: timeFmt.string(from: start),
            endTime: timeFmt.string(from: end),
            durationMinutes: duration,
            breakDurationMinutes: breakMinutes,
            recap: recap,
            calendarEventIdentifier: nil,
            startEpoch: start.timeIntervalSince1970,
            endEpoch: end.timeIntervalSince1970,
            intention: intention,
            calendarTitle: calendarTitle,
            intentionAchieved: intentionAchieved,
            endedEarly: endedEarly,
            interruptionReason: endedEarly ? interruptionReason : "",
            nextStep: nextStep
        )
    }

    // MARK: - Platform blur (macOS only)

    private func showBlur() {
        #if os(macOS)
        // The focus session is over: drop its dimming before the recap's.
        HyperFocusManager.shared.end()
        ScreenBlurManager.shared.showBlur()
        // Grow the (possibly mini-player–sized or docked) window back to a
        // comfortable, centered size so the recap editor is fully usable.
        MacWindowManager.shared.growForRecap()
        #endif
    }

    private func hideBlur() {
        #if os(macOS)
        ScreenBlurManager.shared.hideBlur()
        #endif
    }
}

#if DEBUG
extension TimerViewModel {
    /// Puts the app on one App Store screen, with the countdown standing still.
    func showScreenshotScene(_ scene: ScreenshotMode.Scene) {
        sessionCount = 4
        focusMinutes = 25
        currentIntention = ScreenshotMode.intention
        switch scene {
        case .resume, .suggestions, .week, .hyperfocus:
            sessionCount = 0
            currentIntention = ""
            phase = .setup
        case .focus:
            secondsRemaining = 17 * 60 + 24
            phase = .focus
        case .recap:
            sessionEndDate = Date()
            sessionStartDate = Date().addingTimeInterval(-18 * 60)
            endedEarly = true
            phase = .breakTransition
            #if os(macOS)
            MacWindowManager.shared.growForRecap()
            #endif
        case .pause:
            secondsRemaining = 3 * 60 + 12
            phase = .takingBreak
        case .next:
            phase = .continuePrompt
        case .summary:
            phase = .summary
            #if os(macOS)
            MacWindowManager.shared.growForSummary()
            #endif
        }
    }
}
#endif
