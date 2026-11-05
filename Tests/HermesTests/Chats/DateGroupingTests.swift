import Foundation
import HermesCore
import Testing
@testable import Hermes

struct DateGroupingTests {
    private let calendar = Calendar.testUTC

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func session(_ id: String, _ lastActive: Date?, pinned: Bool = false) -> SessionSummary {
        SessionSummary(id: id, title: id, pinned: pinned, lastActive: lastActive)
    }

    private func titles(_ sessions: [SessionSummary]) -> [String] {
        DateGrouping.group(sessions, now: testNow, calendar: calendar).map(\.title)
    }

    // now = Thu 2026-11-05 14:00 UTC

    @Test func bucketsFollowTheDocumentedBoundaries() {
        let cases: [(String, Date, SessionSectionKey)] = [
            ("just now", testNow, .today),
            ("midnight today", date(2026, 11, 5, 0, 0), .today),
            ("a minute before midnight", date(2026, 11, 4, 23, 59), .yesterday),
            ("start of yesterday", date(2026, 11, 4, 0, 0), .yesterday),
            ("before yesterday", date(2026, 11, 3, 23, 0), .previous7Days),
            ("7 days back, start of day", date(2026, 10, 29, 0, 0), .previous7Days),
            ("just beyond 7 days", date(2026, 10, 28, 23, 59), .previous30Days),
            ("30 days back, start of day", date(2026, 10, 6, 0, 0), .previous30Days),
            ("just beyond 30 days", date(2026, 10, 5, 23, 59), .month(year: 2026, month: 10)),
            ("early this year", date(2026, 1, 15), .month(year: 2026, month: 1)),
            ("last year", date(2025, 12, 31), .year(2025)),
            ("long ago", date(2019, 3, 1), .year(2019)),
        ]
        for (name, when, expected) in cases {
            #expect(DateGrouping.key(for: when, now: testNow, calendar: calendar) == expected, Comment(rawValue: name))
        }
    }

    @Test func aMissingTimestampFallsIntoEarlier() {
        #expect(DateGrouping.key(for: nil, now: testNow, calendar: calendar) == .earlier)
        #expect(titles([session("x", nil)]) == ["Earlier"])
    }

    @Test func titlesMatchTheSpec() {
        let sessions = [
            session("a", date(2026, 11, 5, 9)),
            session("b", date(2026, 11, 4, 9)),
            session("c", date(2026, 11, 1, 9)),
            session("d", date(2026, 10, 20, 9)),
            session("e", date(2026, 9, 3, 9)),
            session("f", date(2025, 6, 3, 9)),
        ]
        #expect(titles(sessions) == ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "September", "2025"])
    }

    @Test func pinnedComeFirstInBackendOrderRegardlessOfDate() {
        let sessions = [
            session("recent", date(2026, 11, 5, 10)),
            session("pinOld", date(2024, 1, 1), pinned: true),
            session("pinNew", date(2026, 11, 5, 13), pinned: true),
        ]
        let groups = DateGrouping.group(sessions, now: testNow, calendar: calendar)
        #expect(groups.map(\.title) == ["Pinned", "Today"])
        #expect(groups[0].sessions.map(\.id) == ["pinOld", "pinNew"], "pinned rows keep the backend order")
        #expect(groups[1].sessions.map(\.id) == ["recent"])
    }

    @Test func unpinnedRowsSortNewestFirstWithBackendOrderBreakingTies() {
        let tie = date(2026, 11, 5, 8)
        let sessions = [
            session("older", date(2026, 11, 5, 7)),
            session("tieA", tie),
            session("newest", date(2026, 11, 5, 12)),
            session("tieB", tie),
        ]
        let groups = DateGrouping.group(sessions, now: testNow, calendar: calendar)
        #expect(groups.count == 1)
        #expect(groups[0].sessions.map(\.id) == ["newest", "tieA", "tieB", "older"])
    }

    @Test func emptyInputHasNoSections() {
        #expect(DateGrouping.group([], now: testNow, calendar: calendar).isEmpty)
    }

    @Test func startedAtIsTheFallbackWhenThereIsNoLastActivity() {
        let row = SessionSummary(id: "s", title: "s", startedAt: date(2026, 11, 4, 9))
        #expect(DateGrouping.group([row], now: testNow, calendar: calendar).map(\.title) == ["Yesterday"])
    }

    @Test func monthTitlesComeFromTheCalendarLocale() {
        var german = calendar
        german.locale = Locale(identifier: "de_DE")
        let groups = DateGrouping.group([session("m", date(2026, 3, 10))], now: testNow, calendar: german)
        #expect(groups.map(\.title) == ["März"])
    }

    @Test func midnightRespectsTheCalendarTimeZone() {
        // 23:30 UTC on Nov 4 is already Nov 5 in Tokyo.
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let late = date(2026, 11, 4, 23, 30)
        #expect(DateGrouping.key(for: late, now: testNow, calendar: tokyo) == .today)
        #expect(DateGrouping.key(for: late, now: testNow, calendar: calendar) == .yesterday)
    }
}
