#if os(macOS)
import AppKit
import Combine

/// An app the user picked for Hyper Focus Mode.
struct HyperFocusApp: Codable, Identifiable, Hashable {
    let bundleID: String
    let name: String

    var id: String { bundleID }
}

/// Hyper Focus Mode: the inverse of the break screen. For the length of a
/// focus session the chosen apps are brought to the front and everything
/// behind them is dimmed.
///
/// This works on whole apps, not single windows, because of what the App Store
/// sandbox allows: raising one particular window of another app needs the
/// Accessibility API, which sandboxed apps can't use, and listing windows by
/// title needs Screen Recording permission. Opening an app and reading the
/// order of on-screen windows need no permission at all.
///
/// The dimming panels sit at the *normal* window level, ordered directly
/// behind the chosen apps' windows at the front. Anything the chosen apps open
/// later therefore appears in front of the dimming on its own. A chosen app's
/// window that is still buried behind other apps stays dimmed until it is
/// brought forward (Window menu, Command-`), because dimming behind it would
/// leave those other apps bright as well.
@MainActor
final class HyperFocusManager: ObservableObject {

    static let shared = HyperFocusManager()

    static let enabledKey = "hyperFocusEnabled"
    static let appsKey = "hyperFocusApps"
    static let maxApps = 3

    /// True while the current focus session uses Hyper Focus Mode.
    @Published private(set) var isActive = false
    /// False while the user has temporarily switched the dimming off.
    @Published private(set) var isDimming = false

    private var targets: [HyperFocusApp] = []
    private var panels: [HyperFocusDimPanel] = []
    private var cancellables: Set<AnyCancellable> = []
    private var raiseTask: Task<Void, Never>?
    /// App switches we cause ourselves must not trigger another round.
    private var ignoreActivationsUntil = Date.distantPast

    private init() {}

    // MARK: - Saved choice

    static func decodeApps(_ data: Data) -> [HyperFocusApp] {
        (try? JSONDecoder().decode([HyperFocusApp].self, from: data)) ?? []
    }

    static func encodeApps(_ apps: [HyperFocusApp]) -> Data {
        (try? JSONEncoder().encode(Array(apps.prefix(maxApps)))) ?? Data()
    }

    // MARK: - Session lifecycle

    /// Starts Hyper Focus for a new focus session, if the user turned it on
    /// and picked at least one app.
    func begin() {
        end()
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        targets = Self.decodeApps(defaults.data(forKey: Self.appsKey) ?? Data())
        guard !targets.isEmpty else { return }
        isActive = true
        startDimming(launchingMissingApps: true)
    }

    /// Ends Hyper Focus. The other apps are left where they are.
    func end() {
        stopDimming()
        isActive = false
        targets = []
    }

    /// Lets the user look at something else without ending the session.
    func toggleDimming() {
        guard isActive else { return }
        if isDimming {
            stopDimming()
        } else {
            startDimming(launchingMissingApps: false)
        }
    }

    // MARK: - Dimming on / off

    private func startDimming(launchingMissingApps: Bool) {
        isDimming = true

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.appActivated(app?.bundleIdentifier)
            }
            .store(in: &cancellables)
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.updatePanelOrder() }
            .store(in: &cancellables)
        // Displays changed: the panels no longer match the screens.
        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                self?.removePanels()
                self?.updatePanelOrder()
            }
            .store(in: &cancellables)
        // Nothing announces another app's window opening, closing or being
        // minimized, so also check once a second.
        Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.updatePanelOrder() }
            .store(in: &cancellables)

        raiseTargets(focusing: targets.first?.bundleID, launchingMissingApps: launchingMissingApps)
    }

    private func stopDimming() {
        raiseTask?.cancel()
        raiseTask = nil
        cancellables.removeAll()
        removePanels()
        isDimming = false
    }

    // MARK: - Bringing the chosen apps forward

    /// Brings every chosen app forward, `focusing` last so it ends up in front
    /// with keyboard focus.
    ///
    /// Goes through NSWorkspace rather than `NSRunningApplication.activate`:
    /// since macOS 14 the latter is ignored unless the caller is the active
    /// app, which stops being true after the first of several apps.
    private func raiseTargets(focusing focusID: String?, launchingMissingApps: Bool) {
        raiseTask?.cancel()
        let ordered = targets.filter { $0.bundleID != focusID }.reversed()
            + targets.filter { $0.bundleID == focusID }
        ignoreActivationsUntil = .distantFuture

        raiseTask = Task { [weak self] in
            for pass in 1...2 {
                // The second pass covers an app whose window didn't come
                // forward the first time, e.g. because it was still launching.
                if pass == 2 {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard self?.needsRaising() == true else { break }
                }
                for app in ordered {
                    guard !Task.isCancelled else { return }
                    let isRunning = !NSRunningApplication
                        .runningApplications(withBundleIdentifier: app.bundleID).isEmpty
                    guard isRunning || launchingMissingApps,
                          let url = NSWorkspace.shared
                              .urlForApplication(withBundleIdentifier: app.bundleID)
                    else { continue }
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    configuration.addsToRecentItems = false
                    _ = try? await NSWorkspace.shared
                        .openApplication(at: url, configuration: configuration)
                    await Self.waitUntilFrontmost(app.bundleID)
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.ignoreActivationsUntil = Date().addingTimeInterval(0.5)
            self.updatePanelOrder()
        }
    }

    /// The open call returns before the app has actually come forward.
    private static func waitUntilFrontmost(_ bundleID: String) async {
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID { return }
            try? await Task.sleep(for: .milliseconds(75))
            if Task.isCancelled { return }
        }
    }

    /// Switching to another app with the Dock or Command-Tab is allowed: it
    /// shows in front of the dimming. Coming back to a chosen app then puts
    /// all of the chosen apps in front of it again.
    private func appActivated(_ bundleID: String?) {
        updatePanelOrder()
        guard Date() > ignoreActivationsUntil,
              let bundleID, targets.contains(where: { $0.bundleID == bundleID })
        else { return }
        Task { [weak self] in
            // The window order settles slightly after the notification.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.isDimming, Date() > self.ignoreActivationsUntil else { return }
            if self.needsRaising() {
                self.raiseTargets(focusing: bundleID, launchingMissingApps: false)
            } else {
                self.updatePanelOrder()
            }
        }
    }

    // MARK: - Window order

    private struct ScreenWindow {
        let number: Int
        let pid: pid_t
    }

    /// Ordinary windows on the current Space, front to back.
    private func onScreenWindows() -> [ScreenWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { entry in
            guard entry[kCGWindowLayer as String] as? Int == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let number = entry[kCGWindowNumber as String] as? Int,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t
            else { return nil }
            return ScreenWindow(number: number, pid: pid)
        }
    }

    private var targetPIDs: Set<pid_t> {
        Set(targets.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID)
                .map(\.processIdentifier)
        })
    }

    /// The chosen apps' windows that are in front with nothing else mixed in,
    /// as a range into `windows`. An app the user switched to on purpose may
    /// sit in front of them.
    private func frontRun(in windows: [ScreenWindow], pids: Set<pid_t>) -> ClosedRange<Int>? {
        guard let first = windows.firstIndex(where: { pids.contains($0.pid) }) else { return nil }
        let end = windows[first...].firstIndex { !pids.contains($0.pid) } ?? windows.endIndex
        return first...(end - 1)
    }

    /// True when some chosen app has windows here but none of them is in the
    /// front run, or another app is still in front of it.
    private func needsRaising() -> Bool {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let windows = onScreenWindows().filter { $0.pid != ownPID }
        let pids = targetPIDs
        guard let run = frontRun(in: windows, pids: pids) else { return false }
        let visible = Set(windows.map(\.pid)).intersection(pids)
        return run.lowerBound > 0 || !visible.isSubset(of: Set(windows[run].map(\.pid)))
    }

    /// Keeps the dimming directly behind the chosen apps' front windows. With
    /// no such window on this Space (all closed, minimized, or the user moved
    /// to another Space) nothing is dimmed.
    private func updatePanelOrder() {
        guard isDimming else { return }
        let panelNumbers = Set(panels.map(\.windowNumber))
        let all = onScreenWindows()
        let windows = all.filter { !panelNumbers.contains($0.number) }
        guard let run = frontRun(in: windows, pids: targetPIDs) else {
            panels.forEach { $0.orderOut(nil) }
            return
        }

        if panels.isEmpty {
            panels = NSScreen.screens.map { screen in
                let panel = HyperFocusDimPanel(screen: screen)
                panel.onClick = { [weak self] in self?.updatePanelOrder() }
                return panel
            }
        }

        // Leave the order alone when it is already right.
        let rearmost = windows[run.upperBound].number
        let directlyBehind = all.drop { $0.number != rearmost }.dropFirst()
            .prefix(panels.count).map(\.number)
        guard Set(directlyBehind) != Set(panels.map(\.windowNumber)) else { return }

        for panel in panels {
            let isAppearing = !panel.isVisible
            if isAppearing { panel.alphaValue = 0 }
            panel.order(.below, relativeTo: rearmost)
            if isAppearing {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.35
                    panel.animator().alphaValue = 1
                }
            }
        }
    }

    private func removePanels() {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }
}

/// One screen's worth of dimming. It swallows clicks, so a stray click can't
/// bring a dimmed app forward, and never comes to the front itself.
private final class HyperFocusDimPanel: NSPanel {

    var onClick: (() -> Void)?

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .normal
        // Same strength as the break screen (see ScreenBlurManager).
        backgroundColor = NSColor(white: 0, alpha: 0.70)
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = false
        hidesOnDeactivate = false       // PomoLedger is in the background here
        isReleasedWhenClosed = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        setAccessibilityElement(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            NSApp.preventWindowOrdering()
            onClick?()
        default:
            super.sendEvent(event)
        }
    }

    /// AppKit would otherwise push the panel below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
#endif
