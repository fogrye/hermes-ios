import HermesCore
import SwiftUI

/// What a content list (Chats, Bots, Schedules) shows until its first answer: its own rows, in its own `List`, sections and
/// headers, drawn under `.redacted(reason: .placeholder)` with nothing to tap. The rows are the ones the last launch listed
/// (kept per server), so the row heights, line counts, sections and order are those of the answer, which replaces them in
/// place: the list, its scroll view and the navigation bar above it (large title, search field, controls) never change, and
/// nothing moves. On a first launch with a server the rows are samples of the commonest shape.
extension View {
    /// One row of a list's loading state: the real row view, redacted, with a sweeping highlight (`.shimmering()`: one
    /// layer animation per row, run by the render server), not hit-testable. VoiceOver reads the first row as `label`
    /// (`identifier` for UI tests) and skips the others.
    func placeholderRow(label: String?, identifier: String) -> some View {
        redacted(reason: .placeholder)
            .shimmering()
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(label ?? "")
            .accessibilityIdentifier(identifier)
            .accessibilityHidden(label == nil)
    }
}

extension AgentBadge {
    /// The avatar of a placeholder row: a neutral shape without initials, never a color that then changes.
    static let placeholderAvatar = AgentBadge(name: " ", placeholder: true)
}

// MARK: - Chats

/// Sample chats for a first launch with a server: a Pinned section and a few date groups.
enum ChatsPlaceholder {
    private typealias Sample = (title: String, preview: String, age: TimeInterval, pinned: Bool)

    private static let samples: [Sample] = [
        ("Planning the Lisbon trip", "Here is a three day itinerary with a food stop each evening and a day in Sintra", 95 * 3600, true),
        ("Sync engine notes", "The conflict resolver keeps the newest write per field, the server merges the rest", 40 * 3600, true),
        ("Packing list", "Done. Everything for four days, with the chargers and the adapter at the top", 600, false),
        ("Fix the flaky login test", "The test taps before the field has focus, which would explain the failures", 5400, false),
        ("Competitor pricing", "I compared the five closest plans in a table with the seat limits next to the prices", 11000, false),
        ("Newsletter subject lines", "Ten options, from plain to playful, each under forty characters long", 30 * 3600, false),
        ("October invoices", "Two of them do not match the bank export: the second is short by twelve euros", 34 * 3600, false),
        ("Regex for dates", "Use a lookahead for the month and day ranges, then one group per part", 4 * 86400, false),
        ("Weekend meal plan", "Five vegetarian dinners, all under forty minutes, with one shopping list", 5 * 86400, false),
        ("Birthday gift ideas", "A chalk bag and a bag of beans from the roaster near the gym, under fifty euros", 6 * 86400, false),
    ]

    static func samples(now: Date) -> [SessionSummary] {
        samples.enumerated().map { index, sample in
            SessionSummary(
                id: "placeholder-\(index)", title: sample.title, preview: sample.preview, pinned: sample.pinned,
                lastActive: now.addingTimeInterval(-sample.age)
            )
        }
    }
}

// MARK: - Bots

/// Sample agents for a first launch with a server: name and handle with a one-line description, the shape most agents
/// have (a description, or the model when there is none).
enum BotsPlaceholder {
    private static let samples: [(name: String, title: String, description: String)] = [
        ("hermes", "Hermes", "Your everyday agent"),
        ("scout", "Scout", "Finds sources and summarises them"),
        ("ledger", "Ledger", "Keeps the books and checks invoices"),
        ("muse", "Muse", "Drafts copy, names and taglines"),
        ("atlas", "Atlas", "Maps codebases and writes docs"),
        ("sage", "Sage", "Reviews plans and asks hard questions"),
    ]

    static func samples(now: Date) -> [BotProfile] {
        samples.enumerated().map { index, sample in
            BotProfile(
                name: "placeholder-\(sample.name)", displayName: sample.title, description: sample.description,
                lastSession: BotSessionRef(id: "", lastActive: now.addingTimeInterval(-Double(index + 1) * 5000))
            )
        }
    }
}

// MARK: - Schedules

/// Sample jobs for a first launch with a server: Active and Paused sections.
enum CronPlaceholder {
    private typealias Sample = (name: String, schedule: String, next: TimeInterval, last: TimeInterval, paused: Bool)

    private static let samples: [Sample] = [
        ("Morning briefing", "Weekdays at 9:00", 32000, 3600 * 15, false),
        ("Competitor watch", "Every 6 hours", 18000, 3600 * 4, false),
        ("Nightly docs build", "Daily at 2:30", 11000, 3600 * 21, false),
        ("Weekly invoice check", "Weekly on Monday at 8:00", 500_000, 3600 * 40, false),
        ("Inbox triage", "Every 2 hours", 0, 3600 * 70, true),
        ("Content ideas", "Weekly on Tuesday at 10:00", 0, 3600 * 120, true),
    ]

    static func samples(now: Date) -> [CronJob] {
        samples.enumerated().map { index, sample in
            CronJob(
                id: "placeholder-\(index)", name: sample.name, scheduleDisplay: sample.schedule, enabled: !sample.paused,
                state: sample.paused ? "paused" : "scheduled", nextRunAt: sample.paused ? nil : now.addingTimeInterval(sample.next),
                lastRunAt: now.addingTimeInterval(-sample.last)
            )
        }
    }
}
