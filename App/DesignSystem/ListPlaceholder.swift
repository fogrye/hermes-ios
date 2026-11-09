import HermesCore
import SwiftUI

/// What a content list shows until its first answer: the list's own row views, filled with sample content and drawn
/// under `.redacted(reason: .placeholder)`. Nothing here has a geometry of its own: the row heights, the avatar, the
/// line counts, the dividers, the section headers, the list style and the insets are the ones of the rows that replace
/// it, so the swap crossfades in place and nothing moves. Sample text only has to be about as long as real text.
/// Each row sweeps a highlight (`.shimmering()`: one layer animation per row, run by the render server, nothing per
/// frame). The list itself is a plain list like the real one (scrolling on, no hit-testing switch: the navigation bar finds
/// its scroll view there, so the large title and the search field are where the real list has them); its rows have nothing
/// to tap.
struct ListPlaceholder<Content: View>: View {
    let label: String
    let identifier: String
    @ViewBuilder var content: Content

    var body: some View {
        List { content }
            .listStyle(.plain)
            .redacted(reason: .placeholder)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }
}

extension AgentBadge {
    /// The avatar of a placeholder row: a neutral shape without initials, never a color that then changes.
    static let placeholderAvatar = AgentBadge(name: " ", placeholder: true)
}

/// One group of sample rows (a section of the placeholder).
private struct SampleGroup<Row>: Identifiable {
    let id: String
    let title: String?
    let rows: [Row]
}

// MARK: - Chats

/// The Chats list as it looks with a Pinned section and a few date groups: `SessionRow`, the same section headers.
struct ChatsPlaceholder: View {
    private typealias Sample = (title: String, preview: String, age: TimeInterval)

    private static let groups: [SampleGroup<Sample>] = [
        SampleGroup(id: "pinned", title: "Pinned", rows: [
            (
                "Planning the Lisbon trip",
                "Here is a three day itinerary with a food stop each evening and one day trip to Sintra", 95 * 3600
            ),
            (
                "Sync engine notes",
                "The conflict resolver keeps the newest write per field and the rest is merged by the server", 40 * 3600
            ),
        ]),
        SampleGroup(id: "today", title: "Today", rows: [
            ("Packing list", "Done.", 600),
            (
                "Fix the flaky login test",
                "Start with the timing of the keyboard: the test taps before the field has focus, which would explain it", 5400
            ),
            (
                "Competitor pricing",
                "I compared the five closest plans and put them in a table with the seat limits next to the prices", 11000
            ),
        ]),
        SampleGroup(id: "yesterday", title: "Yesterday", rows: [
            (
                "Newsletter subject lines",
                "Ten options, from plain to playful, each under forty characters so they do not get cut off", 30 * 3600
            ),
            ("October invoices", "Two of them do not match the bank export: the second is short by twelve euros", 34 * 3600),
        ]),
        SampleGroup(id: "week", title: "Previous 7 Days", rows: [
            ("Regex for dates", "Use a lookahead for the month and day ranges", 4 * 86400),
            (
                "Weekend meal plan",
                "Five vegetarian dinners, all under forty minutes, with one shopping list for the lot", 5 * 86400
            ),
            (
                "Birthday gift ideas",
                "A chalk bag and a good bag of beans from the roaster near the gym come in under fifty euros", 6 * 86400
            ),
        ]),
    ]

    var body: some View {
        let now = Date()
        ListPlaceholder(label: "Loading sessions", identifier: "chats.skeleton") {
            ForEach(Self.groups) { group in
                Section {
                    ForEach(Array(group.rows.enumerated()), id: \.offset) { index, sample in
                        SessionRow(
                            session: SessionSummary(
                                id: "placeholder-\(group.id)-\(index)", title: sample.title, preview: sample.preview,
                                lastActive: now.addingTimeInterval(-sample.age)
                            ),
                            now: now, agent: .placeholderAvatar
                        )
                        .shimmering()
                        .rowDivider(isLast: index == group.rows.count - 1)
                    }
                } header: {
                    if let title = group.title { Text(title) }
                }
            }
        }
    }
}

// MARK: - Bots

/// The Bots list: `BotRow` (name and handle, description, last message), one unsectioned block.
struct BotsPlaceholder: View {
    private typealias Sample = (name: String, title: String, description: String, preview: String, age: TimeInterval)

    private static let rows: [Sample] = [
        ("scout", "Scout", "Finds sources and summarises them", "Three new papers on retrieval, summarised below", 1200),
        ("hermes", "Hermes", "Your everyday agent", "Sure, here is the plan for the trip", 5400),
        ("ledger", "Ledger", "Keeps the books and checks invoices", "Two invoices do not match the export", 18000),
        ("muse", "Muse", "Drafts copy, names and taglines", "Ten subject lines, plain to playful", 90000),
        ("atlas", "Atlas", "Maps codebases and writes docs", "The auth module has three entry points", 200000),
        ("sage", "Sage", "Reviews plans and asks hard questions", "What happens if the sync fails halfway?", 400000),
        ("quill", "Quill", "Edits long documents", "I trimmed the intro by a third", 700000),
    ]

    var body: some View {
        let now = Date()
        ListPlaceholder(label: "Loading bots", identifier: "bots.skeleton") {
            Section {
                ForEach(Array(Self.rows.enumerated()), id: \.offset) { index, sample in
                    BotRow(
                        bot: BotProfile(
                            name: sample.name, displayName: sample.title, description: sample.description,
                            canonicalSession: BotSessionRef(
                                id: "placeholder-\(index)", preview: sample.preview, lastActive: now.addingTimeInterval(-sample.age)
                            )
                        ),
                        avatar: nil, now: now, placeholder: true
                    )
                    .shimmering()
                    .rowDivider(isLast: index == Self.rows.count - 1)
                }
            }
        }
    }
}

// MARK: - Schedules

/// The Scheduled list: `CronRow`, Active and Paused sections with the same headers.
struct CronPlaceholder: View {
    private typealias Sample = (name: String, schedule: String, next: TimeInterval, last: TimeInterval)

    private static let groups: [SampleGroup<Sample>] = [
        SampleGroup(id: "active", title: "Active", rows: [
            ("Morning briefing", "Weekdays at 9:00", 32000, 3600 * 15),
            ("Competitor watch", "Every 6 hours", 18000, 3600 * 4),
            ("Nightly docs build", "Daily at 2:30", 11000, 3600 * 21),
            ("Weekly invoice check", "Weekly on Monday at 8:00", 500_000, 3600 * 40),
            ("Backup reminder", "Weekly on Friday at 18:00", 250_000, 3600 * 90),
        ]),
        SampleGroup(id: "paused", title: "Paused", rows: [
            ("Inbox triage", "Every 2 hours", 0, 3600 * 70),
            ("Content ideas", "Weekly on Tuesday and Thursday at 10:00", 0, 3600 * 120),
        ]),
    ]

    var body: some View {
        let now = Date()
        ListPlaceholder(label: "Loading scheduled jobs", identifier: "cron.skeleton") {
            ForEach(Self.groups) { group in
                let paused = group.id == "paused"
                Section {
                    ForEach(Array(group.rows.enumerated()), id: \.offset) { index, sample in
                        CronRow(
                            job: CronJob(
                                id: "placeholder-\(group.id)-\(index)", name: sample.name, scheduleDisplay: sample.schedule,
                                enabled: !paused, state: paused ? "paused" : "scheduled",
                                nextRunAt: paused ? nil : now.addingTimeInterval(sample.next),
                                lastRunAt: now.addingTimeInterval(-sample.last)
                            ),
                            now: now, running: false, agent: .placeholderAvatar
                        )
                        .shimmering()
                        .rowDivider(isLast: index == group.rows.count - 1)
                    }
                } header: {
                    if let title = group.title { Text(title) }
                }
            }
        }
    }
}
