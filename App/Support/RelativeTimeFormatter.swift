import Foundation

/// Compact ages for list rows: "now", "2m", "3h", "Yesterday", "Oct 3", "Oct 3, 2025".
nonisolated struct RelativeTimeFormatter: Sendable {
    var calendar: Calendar

    init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    func string(for date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3_600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600))h" }

        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }

        // Value-type format styles are cheap to build; no per-call `DateFormatter` allocation.
        let style = Date.FormatStyle(
            date: .omitted, time: .omitted,
            locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone
        )
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(sameYear ? style.month(.abbreviated).day() : style.month(.abbreviated).day().year())
    }
}
