# PomoLedger

A Pomodoro-style focus timer for iOS, iPadOS, and macOS. PomoLedger tracks focus and break sessions, lets you record an intention for each session, and keeps a history you can review, export, or sync across your own devices.

## Features

- Focus / break timer with configurable durations
- Session intentions, tracked and recorded even when a session isn't completed
- Session history and recap view
- Continuity between sessions: a Resume card with where you left off, an "I'm tasked to…" list of commitments, a parked list of unfinished threads, and a note to yourself for tomorrow
- Optional task suggestions from Reminders or a Markdown file or folder (such as an Obsidian vault), read-only
- A Shortcuts action, "Add Task to PomoLedger", so tasks from Things, Agenda, OmniFocus, or any other app with Shortcuts support can be sent in
- Optional morning briefing, recap suggestions (a next step and a calendar title), and an on-demand weekly review, all written on-device by Apple Intelligence (iOS/iPadOS/macOS 26 and later, where available)
- Optional daily Markdown note (`YYYY-MM-DD.md`) written to a folder you choose, such as an Obsidian vault
- Calendar export — add completed sessions directly to a calendar of your choice
- Optional iCloud sync of session data across your own devices
- Live Activity / Dynamic Island countdown (iOS/iPadOS)
- Menu bar mini-player during focus sessions (macOS)
- Hyper Focus Mode: bring up to three apps to the front for the focus session and dim everything else (macOS)

## Platforms & Requirements

- iOS 17+, iPadOS 17+, macOS 14+
- Built with SwiftUI and WidgetKit
- Xcode 16 or later to build from source

## Building

1. Clone the repository.
2. Open `PomoLedger.xcodeproj` in Xcode.
3. Select the `PomoLedger` scheme and a simulator or device.
4. Build and run.

The `PomoWidgExtension` target provides the Live Activity widget and is embedded automatically when building the main app.

## Support

Found a bug or have a feature request? Open an issue on this repository, or reach out at pomo@scruggsfam.rocks.

## Privacy Policy

_Last updated: December 27, 2026_

This section serves as PomoLedger's privacy policy for App Store purposes.

### Summary

PomoLedger does not collect, transmit, or sell any personal data to its developer or to any third party. There are no accounts, no analytics SDKs, no advertising SDKs, no crash-reporting services, and no servers operated by the developer. The app has no network access beyond Apple's own system frameworks described below.

### Data stored on your device

Your session history, timer settings, and session intentions are stored locally on your device by the app. This data is never transmitted to the developer or to any third party.

If you turn on the daily Markdown note in Settings, PomoLedger also writes a plain-text file per day (your intentions, recaps, commitments, and notes) to the folder you choose, or to a `daily` folder next to your recaps. It is off by default, and the files stay wherever you put them.

### iCloud (optional)

If you choose to enable iCloud storage in Settings, your session data files are saved to your personal iCloud account via Apple's iCloud Drive. This lets your session history sync across your own devices signed into the same Apple ID. This data is stored in your iCloud account under your control — the developer has no access to it. See Apple's [iCloud privacy practices](https://www.apple.com/legal/privacy/en-ww/) for how Apple handles iCloud data.

### Calendar access (optional)

If you enable calendar export in Settings, PomoLedger uses Apple's EventKit framework to add your completed focus sessions to a calendar you choose in the Calendar app. This requires your explicit permission (requested the first time you enable the feature) and happens entirely on your device. No calendar data is sent to the developer or any third party.

### Reminders and Markdown tasks (optional)

If you turn on task suggestions in Settings, PomoLedger can read your open reminders (using Apple's EventKit framework, with your explicit permission, requested only when you turn the feature on) and unchecked `- [ ]` items from a Markdown file or folder you choose. These are shown on the Setup screen as one-tap suggestions for your intention. PomoLedger only reads them: it never changes, completes, or deletes anything, and nothing is sent to the developer or any third party. Both are off by default. Markdown subtasks and headings are kept in the suggestions; Apple does not share Reminders subtasks or sections with other apps, so those appear as separate items. Anything that looks like a password or access token is never shown as a suggestion.

### Shortcuts

PomoLedger provides an "Add Task to PomoLedger" action for the Shortcuts app. It only adds a task you pass to it to your own list, on your device. Which other apps you connect to it is up to you.

### Apple Intelligence features (optional)

PomoLedger can use Apple's on-device Foundation Models framework (Apple Intelligence) in three places: a morning briefing summarizing your recent recaps and open tasks, suggestions for a next step and a calendar title after you write a recap, and a "week in review" you ask for from the History screen. All of it runs entirely on your device: your text is not sent to the developer, to Apple's servers, or to any third party. The briefing and recap suggestions are off by default, the weekly review runs only when you tap it, and all three are offered only on devices where Apple Intelligence is available. Suggestions are never applied for you, and anything that looks like a password or access token is never suggested.

### Hyper Focus Mode (optional, macOS)

If you turn on Hyper Focus Mode, PomoLedger shows the apps you have open so you can pick up to three, and during a focus session it checks the order of the windows on screen so it can dim everything behind those apps. It never reads window titles or contents. Only your chosen apps are remembered, on your Mac, and nothing is sent to the developer or any third party. It is off by default.

### Notifications

PomoLedger schedules local notifications on your device to alert you when a focus or break session ends. These are generated entirely on-device and are not push notifications delivered through a remote server.

### Third-party services

PomoLedger does not integrate any third-party analytics, advertising, or crash-reporting SDKs.

### Children's privacy

PomoLedger is not directed at children and does not knowingly collect personal information from children.

### Changes to this policy

Any changes to this privacy policy will be posted on this page with an updated "Last updated" date above.

### Contact

Questions about this policy can be sent to pomo@scruggsfam.rocks.

## Acknowledgments

The continuity features (resume where you left off, commitments, the daily note, and the note for tomorrow) are inspired by [Steward](https://github.com/acodega/steward) by Adam Codega, released under the MIT License.

## License

© 2026 PomoLedger. All rights reserved.
