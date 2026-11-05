import Foundation

/// The frequency presets of the job editor (Desktop's `cron-job-model.ts` presets) and the text they stand for.
public enum CronFrequency: String, CaseIterable, Hashable, Sendable, Identifiable {
    case daily, weekdays, weekly, monthly, hourly, every15Minutes, custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .daily: "Daily"
        case .weekdays: "Weekdays"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        case .hourly: "Hourly"
        case .every15Minutes: "Every 15 minutes"
        case .custom: "Custom"
        }
    }

    /// The preset runs at a chosen time of day.
    public var usesTime: Bool {
        switch self {
        case .daily, .weekdays, .weekly, .monthly: true
        case .hourly, .every15Minutes, .custom: false
        }
    }
}

/// The schedule the editor shows: a preset with its time, or a custom expression.
public struct CronScheduleDraft: Hashable, Sendable {
    public var frequency: CronFrequency
    public var hour: Int
    public var minute: Int
    public var custom: String

    public init(frequency: CronFrequency = .daily, hour: Int = 9, minute: Int = 0, custom: String = "") {
        self.frequency = frequency
        self.hour = hour
        self.minute = minute
        self.custom = custom
    }

    /// The draft of an existing schedule: a preset when the expression is exactly one, else custom.
    public init(expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = CronSchedulePreset.preset(of: trimmed) {
            self.init(frequency: parsed.frequency, hour: parsed.hour, minute: parsed.minute)
        } else {
            self.init(frequency: .custom, custom: trimmed)
        }
    }

    /// What the server receives (`0 9 * * *`, or the custom text as typed, trimmed).
    public var expression: String {
        switch frequency {
        case .daily: "\(minute) \(hour) * * *"
        case .weekdays: "\(minute) \(hour) * * 1-5"
        case .weekly: "\(minute) \(hour) * * 1"
        case .monthly: "\(minute) \(hour) 1 * *"
        case .hourly: "0 * * * *"
        case .every15Minutes: "*/15 * * * *"
        case .custom: custom.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

public enum CronSchedulePreset {
    /// The preset (and time) an expression is exactly, `nil` for anything else.
    public static func preset(of expression: String) -> (frequency: CronFrequency, hour: Int, minute: Int)? {
        let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else { return nil }
        if fields == ["0", "*", "*", "*", "*"] { return (.hourly, 9, 0) }
        if fields == ["*/15", "*", "*", "*", "*"] { return (.every15Minutes, 9, 0) }
        guard let minute = number(fields[0], in: 0...59), let hour = number(fields[1], in: 0...23) else { return nil }
        switch (fields[2], fields[3], fields[4]) {
        case ("*", "*", "*"): return (.daily, hour, minute)
        case ("*", "*", "1-5"): return (.weekdays, hour, minute)
        case ("*", "*", "1"): return (.weekly, hour, minute)
        case ("1", "*", "*"): return (.monthly, hour, minute)
        default: return nil
        }
    }

    /// "Daily at 9:00", "Weekdays at 9:00", "Weekly on Monday at 9:00", "Monthly on the 1st at 9:00", "Hourly",
    /// "Every 15 minutes"; `nil` for an expression with no plain reading.
    public static func humanized(_ expression: String) -> String? {
        let fields = expression.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else { return nil }
        if fields == ["0", "*", "*", "*", "*"] { return "Hourly" }
        let everyMinuteStep = fields[1...].allSatisfy { $0 == "*" } && fields[0].hasPrefix("*/")
        if everyMinuteStep, let step = number(String(fields[0].dropFirst(2)), in: 1...59) {
            return step == 1 ? "Every minute" : "Every \(step) minutes"
        }
        guard let minute = number(fields[0], in: 0...59) else { return nil }
        if fields[1...].allSatisfy({ $0 == "*" }) { return "Every hour at :\(twoDigits(minute))" }
        guard let hour = number(fields[1], in: 0...23) else { return nil }
        let time = timeText(hour: hour, minute: minute)
        switch (fields[2], fields[3], fields[4]) {
        case ("*", "*", "*"): return "Daily at \(time)"
        case ("*", "*", "1-5"): return "Weekdays at \(time)"
        case ("1", "*", "*"): return "Monthly on the 1st at \(time)"
        case ("*", "*", let day):
            guard let weekday = number(day, in: 0...7) else { return nil }
            return "Weekly on \(weekdayNames[weekday % 7]) at \(time)"
        default: return nil
        }
    }

    /// "Every 15 minutes", "Every 2 hours", "Every day".
    public static func humanizedInterval(minutes: Int) -> String {
        guard minutes > 0 else { return "Every \(minutes) minutes" }
        if minutes.isMultiple(of: 1440) { return minutes == 1440 ? "Every day" : "Every \(minutes / 1440) days" }
        if minutes.isMultiple(of: 60) { return minutes == 60 ? "Every hour" : "Every \(minutes / 60) hours" }
        return minutes == 1 ? "Every minute" : "Every \(minutes) minutes"
    }

    /// `9:00`, `14:05`.
    public static func timeText(hour: Int, minute: Int) -> String { "\(hour):\(twoDigits(minute))" }

    private static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    private static func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    private static func number(_ text: String, in range: ClosedRange<Int>) -> Int? {
        guard !text.isEmpty, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber), let value = Int(text), range.contains(value)
        else { return nil }
        return value
    }
}

/// Short relative times of the job rows.
public enum CronTiming {
    /// How late a due job may be before it counts as overdue (the scheduler ticks within seconds).
    public static let overdueGrace: TimeInterval = 120

    /// "in 12m", "in 2h", "in 3d", "in <1m".
    public static func until(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 60 { return "in <1m" }
        if seconds < 3600 { return "in \(Int(seconds / 60))m" }
        if seconds < 86400 { return "in \(Int(seconds / 3600))h" }
        return "in \(Int(seconds / 86400))d"
    }

    /// "now", "5m ago", "2h ago", "3d ago".
    public static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        return "\(Int(seconds / 86400))d ago"
    }

    /// "9:00" today, "Nov 3, 9:00" before.
    public static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let time = CronSchedulePreset.timeText(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        let month = calendar.shortMonthSymbols[(parts.month ?? 1) - 1]
        return "\(month) \(parts.day ?? 1), \(time)"
    }

    /// The next run as the list shows it: "in 2h" or "Overdue since 9:00"; `nil` for a job that will not run on its own.
    public static func nextRunText(for job: CronJob, now: Date, calendar: Calendar = .current) -> String? {
        guard job.phase == .active, let next = job.nextRunAt else { return nil }
        if job.isRunning { return "Running now" }
        if next < now.addingTimeInterval(-overdueGrace) { return "Overdue since \(clock(next, now: now, calendar: calendar))" }
        return until(next, now: now)
    }

    /// "45s", "2m 05s", "1h 3m".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(String(format: "%02d", total % 60))s" }
        return "\(total / 3600)h \(total % 3600 / 60)m"
    }
}
