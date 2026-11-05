import Foundation
import Testing
@testable import Hermes

struct RelativeTimeFormatterTests {
    private let formatter = RelativeTimeFormatter(calendar: .testUTC)

    private func string(secondsAgo: TimeInterval) -> String {
        formatter.string(for: testNow.addingTimeInterval(-secondsAgo), now: testNow)
    }

    @Test func underAMinuteIsNow() {
        #expect(string(secondsAgo: 0) == "now")
        #expect(string(secondsAgo: 59) == "now")
    }

    @Test func futureDatesNeverShowNegativeAges() {
        #expect(string(secondsAgo: -3_600) == "now")
    }

    @Test func minutesAndHours() {
        #expect(string(secondsAgo: 60) == "1m")
        #expect(string(secondsAgo: 2 * 60 + 30) == "2m")
        #expect(string(secondsAgo: 59 * 60 + 59) == "59m")
        #expect(string(secondsAgo: 3_600) == "1h")
        #expect(string(secondsAgo: 3 * 3_600 + 10) == "3h")
        #expect(string(secondsAgo: 23 * 3_600 + 3_599) == "23h")
    }

    @Test func yesterdayIsACalendarDayNotATwentyFourHourWindow() {
        // now = Nov 5 14:00; 25 h ago = Nov 4 13:00
        #expect(string(secondsAgo: 25 * 3_600) == "Yesterday")
        // 47 h ago = Nov 3 15:00 → two calendar days back
        #expect(string(secondsAgo: 47 * 3_600) == "Nov 3")
    }

    @Test func olderDatesUseMonthAndDay() {
        let october = Calendar.testUTC.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 9))!
        #expect(formatter.string(for: october, now: testNow) == "Oct 3")
    }

    @Test func datesFromEarlierYearsIncludeTheYear() {
        let old = Calendar.testUTC.date(from: DateComponents(year: 2025, month: 10, day: 3, hour: 9))!
        #expect(formatter.string(for: old, now: testNow) == "Oct 3, 2025")
    }
}
