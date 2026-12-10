import Foundation

/// Renders one day of PomoLedger data as plain Markdown (`YYYY-MM-DD.md`).
///
/// The layout is deliberately simple and stable — YAML front matter, `##`
/// section headings, and `- [ ]` / `- [x]` task lines — so Obsidian, other
/// notes apps, or an AI agent can parse it. Sections with nothing to say are
/// omitted.
enum DailyNoteBuilder {

    /// - Parameters:
    ///   - date: the day as "YYYY-MM-DD" (matches `PomodoroSession.date`).
    ///   - sessions: that day's sessions, in any order.
    ///   - commitments: every commitment; open ones are always listed, done
    ///     ones only if completed on `date`.
    ///   - tomorrowNote: shown when it was written on `date`.
    static func markdown(
        date: String,
        sessions: [PomodoroSession],
        commitments: [Commitment],
        tomorrowNote: TomorrowNote?
    ) -> String {
        let sessions = sessions.sorted { $0.startEpoch < $1.startEpoch }
        var out = ""

        let focusMinutes = sessions.reduce(0) { $0 + $1.durationMinutes }
        out += "---\n"
        out += "date: \(date)\n"
        out += "sessions: \(sessions.count)\n"
        out += "focus_minutes: \(focusMinutes)\n"
        out += "---\n\n"
        out += "# \(date)\n"

        // Focus — each distinct intention, with whether it was achieved.
        let intentions = sessions.filter { !$0.intention.isEmpty }
        if !intentions.isEmpty {
            out += "\n## Focus\n\n"
            for s in intentions {
                out += "- \(oneLine(s.intention))"
                    + (s.intentionAchieved ? "" : " (not finished)") + "\n"
            }
        }

        // Sessions
        out += "\n## Sessions\n\n"
        if sessions.isEmpty {
            out += "_No sessions recorded._\n\n"
        }
        for s in sessions {
            out += "### Session \(s.sessionNumber) · \(s.startTime)–\(s.endTime) (\(s.durationMinutes) min)\n\n"
            if !s.intention.isEmpty {
                out += "- Intention: \(oneLine(s.intention))\n"
                out += "- Achieved: \(s.intentionAchieved ? "yes" : "no")\n"
            }
            if !s.recap.isEmpty {
                out += "- Recap: \(indented(s.recap))\n"
            }
            out += "\n"
        }

        // Interruptions
        let interrupted = sessions.filter { $0.endedEarly }
        if !interrupted.isEmpty {
            out += "## Interruptions\n\n"
            for s in interrupted {
                let reason = s.interruptionReason.isEmpty
                    ? "ended early" : "ended early: \(oneLine(s.interruptionReason))"
                out += "- Session \(s.sessionNumber) (\(s.endTime)) \(reason)\n"
            }
            out += "\n"
        }

        // Where I left off
        let leftOff = sessions.filter { !$0.nextStep.isEmpty }
        if !leftOff.isEmpty {
            out += "## Where I left off\n\n"
            for s in leftOff {
                out += "- Session \(s.sessionNumber): \(oneLine(s.nextStep))\n"
            }
            out += "\n"
        }

        // Commitments
        let open = commitments.filter(\.isOpen).sorted { $0.createdAt < $1.createdAt }
        let doneToday = commitments.filter { c in
            guard let done = c.completedAt else { return false }
            return dayString(done) == date
        }.sorted { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }
        if !open.isEmpty || !doneToday.isEmpty {
            out += "## Commitments\n\n"
            for c in open { out += "- [ ] \(commitmentLine(c))\n" }
            for c in doneToday { out += "- [x] \(commitmentLine(c))\n" }
            out += "\n"
        }

        // For tomorrow
        if let note = tomorrowNote, !note.items.isEmpty, dayString(note.createdAt) == date {
            out += "## For tomorrow\n\n"
            for item in note.items { out += "- \(oneLine(item))\n" }
        }

        // Single trailing newline.
        while out.hasSuffix("\n\n") { out.removeLast() }
        return out
    }

    // MARK: - Helpers

    private static func commitmentLine(_ c: Commitment) -> String {
        c.person.isEmpty ? oneLine(c.text) : "\(oneLine(c.text)) — \(oneLine(c.person))"
    }

    /// Collapses newlines so single-line fields stay on one list line.
    private static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Keeps a multi-line value inside its list item by indenting
    /// continuation lines (for list items) — pass `prefix: ""` for plain paragraphs.
    private static func indented(_ s: String, prefix: String = "  ") -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .enumerated()
            .map { $0.offset == 0 ? $0.element : prefix + $0.element }
            .joined(separator: "\n")
    }

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
