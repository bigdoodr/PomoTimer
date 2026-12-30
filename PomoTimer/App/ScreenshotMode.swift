#if DEBUG
import Foundation
#if os(macOS)
import AppKit
#endif

/// App Store capture support, in Debug builds only. Launch with
/// `-screenshotScene <scene>` (see scripts/capture_screenshots.sh) and the app
/// opens straight on that screen with made-up data.
///
/// Nothing real is read or changed: the demo files live in a temporary folder,
/// and the settings go in the arguments domain, which is never saved.
enum ScreenshotMode {

    nonisolated enum Scene: String, CaseIterable {
        case resume, suggestions, focus, recap, week, summary
        /// Mac only: Setup with Hyper Focus Mode turned on.
        case hyperfocus
    }

    nonisolated static let scene: Scene? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-screenshotScene"), i + 1 < args.count else { return nil }
        return Scene(rawValue: args[i + 1].lowercased())
    }()

    nonisolated static var isOn: Bool { scene != nil }

    static let intention = "Draft the spring newsletter"
    static let recapText = "Outlined all four sections and wrote the opening story."
    static let nextStep = "Pick photos for the volunteer spotlight"

    /// Folder holding the demo recaps.json and its neighbors. Created, and the
    /// settings applied, the first time it's asked for.
    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PomoLedger-Screenshots", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        writeDemoFiles(in: dir)
        return dir
    }()

    static var tasksURL: URL { directory.appendingPathComponent("Projects.md") }

    /// Call before any view reads its settings.
    static func prepare() {
        guard let scene else { return }
        _ = directory

        var settings = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        settings["hasSeenSettingsTip"] = true
        settings["lastSeenWhatsNewID"] = SetupView.whatsNewID
        settings["dismissedResumeID"] = ""
        settings[SessionStore.customJSONDirectoryKey] = "/iCloud Drive/PomoLedger"
        settings[SessionStore.dailyNoteEnabledKey] = false
        settings[SessionStore.autoRolloverModeKey] = SessionStore.RolloverMode.off.rawValue
        settings[TaskSuggestionStore.remindersEnabledKey] = false
        settings[TaskSuggestionStore.markdownEnabledKey] = scene == .suggestions
        settings[BriefingService.enabledKey] = scene == .suggestions
        settings["pomoMiniPlayer"] = false
        #if os(macOS)
        settings["windowCornerPreference"] = "none"
        settings[HyperFocusManager.enabledKey] = scene == .hyperfocus
        settings[HyperFocusManager.appsKey] = HyperFocusManager.encodeApps([
            HyperFocusApp(bundleID: "com.apple.Notes", name: "Notes"),
            HyperFocusApp(bundleID: "com.apple.Safari", name: "Safari"),
        ])
        #endif
        UserDefaults.standard.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
    }

    // MARK: - Example Apple Intelligence text

    // The simulator has no on-device model, so these stand in for its output.

    static let briefing = BriefingResult(
        summary: "Yesterday you finished the budget summary and started the spring newsletter. You still owe Priya the revised schedule, and the volunteer spotlight needs photos. The newsletter is a good place to start.",
        intentions: ["Confirm the print deadline"]
    )

    static func weeklySummary(for sessions: [PomodoroSession]) -> WeeklySummary {
        WeeklySummary(
            overview: "You spent most of the week on the spring newsletter and the community garden budget. Mornings were for writing, and afternoons went to planning and replies.",
            highlights: [
                "Finished the garden budget summary",
                "Outlined all four newsletter sections",
                "Booked the venue for the open house",
            ],
            carryOver: ["Send Priya the revised schedule"],
            sessionCount: sessions.count,
            focusMinutes: sessions.reduce(0) { $0 + $1.durationMinutes },
            generatedAt: Date()
        )
    }

    // MARK: - Demo data

    private static func writeDemoFiles(in dir: URL) {
        /// (days ago, hour, minute, minutes focused, intention, recap)
        var plan: [(Int, Int, Int, Int, String, String)] = [
            (4, 9, 5, 25, "Garden budget: gather receipts", "Sorted every receipt by month."),
            (4, 9, 40, 25, "Garden budget: gather receipts", "Entered the last two months."),
            (4, 14, 0, 45, "Plan the open house", "Compared three venues and shortlisted two."),
            (3, 9, 10, 50, "Garden budget summary", "Drafted the summary table."),
            (3, 13, 30, 25, "Plan the open house", "Booked the venue."),
            (2, 9, 0, 25, "Newsletter: collect stories", "Four stories in, one to chase."),
            (2, 10, 0, 25, "Answer the backlog", "Inbox is back to zero."),
            (1, 9, 15, 45, "Garden budget summary", "Finished the summary and sent it."),
        ]
        // The resume card shows the newest session, so what comes last depends
        // on the scene: the wrap-up needs sessions from today, the rest open
        // on a new morning.
        let scene = Self.scene ?? .resume
        if scene == .summary || scene == .recap {
            plan += [
                (0, 0, 5, 25, "Garden budget follow-up", "Answered the committee's questions."),
                (0, 0, 40, 45, "Newsletter: opening story", "Wrote and edited the opening story."),
                (0, 1, 35, 25, intention, recapText),
            ]
        } else {
            plan.append((1, 10, 15, 25, intention, recapText))
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var number = 0
        var previousDay = -1
        var sessions: [PomodoroSession] = []
        for (index, item) in plan.enumerated() {
            let (daysAgo, hour, minute, minutes, intention, recap) = item
            number = daysAgo == previousDay ? number + 1 : 1
            previousDay = daysAgo
            let isLast = index == plan.count - 1
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
            let start = day.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
            sessions.append(PomodoroSession(
                sessionNumber: number,
                start: start,
                end: start.addingTimeInterval(TimeInterval(minutes * 60)),
                durationMinutes: minutes,
                breakDurationMinutes: 5,
                recap: recap,
                intention: intention,
                intentionAchieved: !isLast,
                nextStep: isLast ? nextStep : ""
            ))
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func write<T: Encodable>(_ value: T, _ name: String) {
            try? encoder.encode(value).write(to: dir.appendingPathComponent(name))
        }
        write(sessions, "recaps.json")

        switch scene {
        case .resume:
            write([
                Commitment(text: "Send the revised schedule", person: "Priya"),
                Commitment(text: "Confirm the print deadline", person: "Newsletter"),
            ], "commitments.json")
            write([ParkedItem(nextStep: "Compare caterers for the open house", intention: "")], "parked.json")
        case .summary:
            write(TomorrowNote(items: ["Bring the signed venue form", "Call the print shop before noon"]), "tomorrow.json")
        default:
            break
        }

        let tasks = """
        ## This week
        - [ ] Spring newsletter
          - [ ] Pick photos for the volunteer spotlight
          - [ ] Proofread the events page
        - [ ] Order seedlings for the garden
        - [ ] Update the volunteer list
        """
        try? tasks.write(to: dir.appendingPathComponent("Projects.md"), atomically: true, encoding: .utf8)
    }

    #if os(macOS)
    /// Saves the front window (or the sheet on it) as a PNG at three times its
    /// point size, so Mac captures are sharp whatever display the Mac has and
    /// need no Screen Recording permission. The path is printed for the script.
    static func captureWindow() async {
        try? await Task.sleep(for: .seconds(4))
        guard let window = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { return }
        window.makeFirstResponder(nil)
        let target = window.attachedSheet ?? window
        guard let view = target.contentView?.superview ?? target.contentView else { return }
        let scale = 3
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = directory.appendingPathComponent("window.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("POMOLEDGER_CAPTURE=\(url.path)")
        print("POMOLEDGER_WINDOW=\(target.windowNumber)")
        fflush(stdout)
    }
    #endif
}
#endif
