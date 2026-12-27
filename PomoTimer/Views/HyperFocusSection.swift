#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Setup screen card for turning on Hyper Focus Mode and picking its apps.
struct HyperFocusSection: View {

    @AppStorage(HyperFocusManager.enabledKey) private var isEnabled = false
    @AppStorage(HyperFocusManager.appsKey) private var appsData = Data()
    @State private var runningApps: [HyperFocusApp] = []

    private var chosenApps: [HyperFocusApp] { HyperFocusManager.decodeApps(appsData) }

    private var availableApps: [HyperFocusApp] {
        runningApps.filter { app in !chosenApps.contains { $0.bundleID == app.bundleID } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $isEnabled.animation()) {
                Label("Hyper Focus Mode", systemImage: "scope")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .tint(Color.pomoIndigo)

            if isEnabled {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Brings up to \(HyperFocusManager.maxApps) apps to the front while you focus and dims everything else.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(chosenApps) { app in
                        chosenRow(app)
                    }

                    if chosenApps.count < HyperFocusManager.maxApps {
                        addMenu
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.pomoSurface, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onAppear(perform: refreshRunningApps)
        .onReceive(workspacePublisher(NSWorkspace.didLaunchApplicationNotification)) { _ in
            refreshRunningApps()
        }
        .onReceive(workspacePublisher(NSWorkspace.didTerminateApplicationNotification)) { _ in
            refreshRunningApps()
        }
    }

    private func chosenRow(_ app: HyperFocusApp) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: icon(for: app))
            Text(app.name)
                .lineLimit(1)
            Spacer()
            Button {
                save(chosenApps.filter { $0.bundleID != app.bundleID })
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove \(app.name)")
            .accessibilityLabel("Remove \(app.name)")
        }
    }

    private var addMenu: some View {
        Menu {
            ForEach(availableApps) { app in
                Button {
                    save(chosenApps + [app])
                } label: {
                    Label {
                        Text(app.name)
                    } icon: {
                        Image(nsImage: icon(for: app))
                    }
                }
            }
            if availableApps.isEmpty {
                Text("Open an app to choose it here")
            }
        } label: {
            Text(chosenApps.isEmpty ? "Choose an App" : "Add Another App")
        }
        .fixedSize()
    }

    private func save(_ apps: [HyperFocusApp]) {
        withAnimation { appsData = HyperFocusManager.encodeApps(apps) }
    }

    /// Apps that are open and show in the Dock, minus PomoLedger itself.
    private func refreshRunningApps() {
        var seen: Set<String> = []
        runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in
                guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                      let name = app.localizedName, seen.insert(id).inserted
                else { return nil }
                return HyperFocusApp(bundleID: id, name: name)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func icon(for app: HyperFocusApp) -> NSImage {
        let image: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSWorkspace.shared.icon(for: .applicationBundle)
        }
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    private func workspacePublisher(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NSWorkspace.shared.notificationCenter.publisher(for: name)
    }
}
#endif
