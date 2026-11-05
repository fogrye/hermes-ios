import Foundation

/// Relative times for rows: ages ("now", "2m", "3h", "Yesterday", "Oct 3", "Oct 3, 2025"; or with a suffix: "2m ago",
/// "3d ago") and countdowns ("in <1m", "in 2h", "in 3d").
nonisolated struct RelativeTimeFormatter: Sendable {
    enum Style: Sendable {
        /// List rows: "2m", "3h", "Yesterday", then dates.
        case compact
        /// Sentences: "2m ago", "3h ago", "3d ago".
        case ago
    }

    var calendar: Calendar

    init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    /// How long `date` lies in the past.
    func string(for date: Date, now: Date, style: Style = .compact) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        switch style {
        case .ago:
            if seconds < 3_600 { return "\(Int(seconds / 60))m ago" }
            if seconds < 86_400 { return "\(Int(seconds / 3_600))h ago" }
            return "\(Int(seconds / 86_400))d ago"
        case .compact:
            if seconds < 3_600 { return "\(Int(seconds / 60))m" }
            if seconds < 86_400 { return "\(Int(seconds / 3_600))h" }
        }

        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }

        // Value-type format styles are cheap to build; no per-call `DateFormatter` allocation.
        let dateStyle = Date.FormatStyle(
            date: .omitted, time: .omitted,
            locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone
        )
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(sameYear ? dateStyle.month(.abbreviated).day() : dateStyle.month(.abbreviated).day().year())
    }

    /// How long until `date`: "in <1m", "in 12m", "in 2h", "in 3d".
    func until(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 60 { return "in <1m" }
        if seconds < 3_600 { return "in \(Int(seconds / 60))m" }
        if seconds < 86_400 { return "in \(Int(seconds / 3_600))h" }
        return "in \(Int(seconds / 86_400))d"
    }
}
