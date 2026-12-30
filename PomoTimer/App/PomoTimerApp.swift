import SwiftUI
#if os(iOS)
import UIKit

/// Runs at process launch, before any window exists. A reply typed into the
/// focus-complete notification can launch the app in the background with no
/// UI at all; the notification delegate and the services it needs must be
/// ready by the time launch finishes, or iOS holds the reply until the user
/// opens the app. (The view model, which used to own them, is only created
/// when a window appears.)
final class PomoAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        NotificationService.shared.configure(
            sessionStore: SessionStore.shared,
            calendarService: CalendarService.shared
        )
        return true
    }
}
#endif

@main
struct PomoTimerApp: App {

    #if os(iOS)
    @UIApplicationDelegateAdaptor(PomoAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var vm = TimerViewModel()
    @Environment(\.scenePhase) private var scenePhase

    #if DEBUG
    init() { ScreenshotMode.prepare() }
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 320, minHeight: 124)
                .environmentObject(vm)
                .environmentObject(vm.sessionStore)
                .environmentObject(vm.calendarService)
                .task {
                    await vm.sessionStore.load()
                    #if DEBUG
                    // App Store captures: open on the requested screen and
                    // skip anything that prompts or restores real state.
                    if let scene = ScreenshotMode.scene {
                        vm.showScreenshotScene(scene)
                        #if os(macOS)
                        await ScreenshotMode.captureWindow()
                        #endif
                        return
                    }
                    #endif
                    // iOS: reopen on the recap if a session ended while the
                    // app wasn't running.
                    vm.restorePendingSessionIfNeeded()
                    // iOS: a break that began from a notification reply (or
                    // before the app was closed) shows its remaining time.
                    vm.resumePendingBreakIfNeeded()
                    await vm.notificationService.requestAuthorization()
                    // Cold launch: clear any Live Activity left over from a
                    // session that finished while the app wasn't running.
                    vm.reconcileLiveActivityOnForeground()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    // Returning from the background (e.g. tapping the Live
                    // Activity): drop a stale activity if we're not mid-countdown.
                    if newPhase == .active {
                        vm.reconcileLiveActivityOnForeground()
                    }
                }
        }
#if os(macOS)
        // Compact default size; grows to full screen during blur phases automatically
        .defaultSize(width: 480, height: 700)
        .windowResizability(.contentMinSize)
#endif
    }
}
