import Foundation
import HermesCore

/// Wording of times in the Scheduled screens (relative ages and countdowns come from `RelativeTimeFormatter`).
nonisolated enum CronText {
    /// "9:00" today, "Nov 3, 9:00" before.
    static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let time = CronSchedulePreset.timeText(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        let month = calendar.shortMonthSymbols[(parts.month ?? 1) - 1]
        return "\(month) \(parts.day ?? 1), \(time)"
    }

    /// "45s", "2m 05s", "1h 3m".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(String(format: "%02d", total % 60))s" }
        return "\(total / 3600)h \(total % 3600 / 60)m"
    }

    /// The slot a timetable row leads with: "07:30" when `date` is today, the weekday ("Mon") within the coming week, else
    /// "Nov 3".
    static func slot(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if (1...6).contains(days) { return calendar.shortWeekdaySymbols[(parts.weekday ?? 1) - 1] }
        return "\(calendar.shortMonthSymbols[(parts.month ?? 1) - 1]) \(parts.day ?? 1)"
    }

    /// "Nov 14 07:30": the start of a run in the history.
    static func stamp(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let month = calendar.shortMonthSymbols[(parts.month ?? 1) - 1]
        return "\(month) \(parts.day ?? 1) " + String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "today 07:30", "yesterday 07:30", else "Nov 12 07:30".
    static func dayClock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return "today \(time)" }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now) ?? now) { return "yesterday \(time)" }
        return stamp(date, calendar: calendar)
    }
}
