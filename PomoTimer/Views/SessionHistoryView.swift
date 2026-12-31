import SwiftUI

/// A scrollable list of all recorded sessions, grouped by date.
/// Presented as a sheet from SetupView.
struct SessionHistoryView: View {

    @EnvironmentObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    /// On-demand "week in review"; only offered where the on-device model runs.
    @State private var weekly = WeeklySummaryService()

    // Sessions grouped by date string "YYYY-MM-DD"
    private var grouped: [(date: String, sessions: [PomodoroSession])] {
        let dict = Dictionary(grouping: store.sessions) { $0.date }
        return dict.keys.sorted(by: >).map { key in
            (date: key, sessions: dict[key]!.sorted { $0.startEpoch < $1.startEpoch })
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.sessions.isEmpty {
                    ContentUnavailableView(
                        "No Sessions Yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Your completed Pomodoro sessions will appear here.")
                    )
                } else {
                    List {
                        if BriefingService.isModelAvailable {
                            Section("Week in review") { weekInReview }
                        }
                        ForEach(grouped, id: \.date) { group in
                            Section(header: Text(formattedDate(group.date))) {
                                ForEach(group.sessions) { session in
                                    SessionRow(session: session)
                                }
                            }
                        }
                    }
                    #if os(iOS)
                    .listStyle(.insetGrouped)
                    #endif
                }
            }
            .navigationTitle("Session History")
#if os(iOS)
            .navigationBarTitleDisplayMode(.large)
#endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // Reuse today's summary if no session has been recorded since.
            .onAppear { weekly.loadCached(store: store) }
        }
        #if os(macOS)
        // A list has no height of its own, so without this the sheet opens
        // showing only its title and the Done button.
        .frame(minWidth: 420, idealWidth: 440, minHeight: 480, idealHeight: 600)
        #endif
    }

    // MARK: - Week in review

    @ViewBuilder
    private var weekInReview: some View {
        switch weekly.state {
        case .idle:
            Button {
                Task { await weekly.generate(store: store) }
            } label: {
                Label("Summarize the last 7 days", systemImage: "sparkles")
            }
            .buttonStyle(.borderless)
            Text("Written on this device from your recaps. Nothing leaves it.")
                .font(.caption)
                .foregroundStyle(.secondary)

        case .working:
            HStack(spacing: 10) {
                ProgressView()
                Text("Writing your summary\u{2026}")
                    .foregroundStyle(.secondary)
            }

        case .ready(let summary):
            VStack(alignment: .leading, spacing: 10) {
                Text(summary.statsLine)
                    .font(.subheadline.weight(.semibold))
                Text(summary.overview)
                    .font(.subheadline)
                if !summary.highlights.isEmpty {
                    bulletBlock("Highlights", summary.highlights)
                }
                if !summary.carryOver.isEmpty {
                    bulletBlock("Carrying over", summary.carryOver)
                }
                HStack {
                    ShareLink(item: summary.shareText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Button("Regenerate") {
                        Task { await weekly.generate(store: store) }
                    }
                    .buttonStyle(.borderless)
                }
                .font(.subheadline)
            }
            .padding(.vertical, 4)

        case .empty:
            Text("No sessions in the last 7 days.")
                .foregroundStyle(.secondary)

        case .failed:
            Text("Couldn\u{2019}t write a summary right now.")
                .foregroundStyle(.secondary)
            Button("Try again") {
                Task { await weekly.generate(store: store) }
            }
            .buttonStyle(.borderless)
        }
    }

    private func bulletBlock(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\u{2022}")
                    Text(item)
                }
                .font(.subheadline)
            }
        }
    }

    private func formattedDate(_ iso: String) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        guard let date = fmt.date(from: iso) else { return iso }
        let out = DateFormatter()
        out.dateStyle = .full
        out.timeStyle = .none
        return out.string(from: date)
    }
}

// MARK: - SessionRow

private struct SessionRow: View {
    let session: PomodoroSession

    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Session \(session.sessionNumber)")
                        .font(.subheadline.weight(.semibold))
                    Text("\(session.startTime) – \(session.endTime)  ·  \(session.durationMinutes) min")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation { expanded.toggle() } }

            if expanded && !session.recap.isEmpty {
                Text(session.recap)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    SessionHistoryView()
        .environmentObject(SessionStore())
}
