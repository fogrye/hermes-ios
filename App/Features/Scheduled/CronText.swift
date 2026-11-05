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
}
