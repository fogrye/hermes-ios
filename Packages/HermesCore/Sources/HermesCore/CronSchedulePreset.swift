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
    /// "Every 15 minutes", "Every 6 hours" (a step that divides the day evenly), "Weekends at 10:00", "Monday to
    /// Wednesday at 9:00"; `nil` for an expression with no plain reading.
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
        if fields[2...].allSatisfy({ $0 == "*" }), fields[1].hasPrefix("*/"),
           let step = number(String(fields[1].dropFirst(2)), in: 1...23), 24.isMultiple(of: step) {
            let base = step == 1 ? "Every hour" : "Every \(step) hours"
            return minute == 0 ? base : "\(base) at :\(twoDigits(minute))"
        }
        guard let hour = number(fields[1], in: 0...23) else { return nil }
        let time = timeText(hour: hour, minute: minute)
        switch (fields[2], fields[3], fields[4]) {
        case ("*", "*", "*"): return "Daily at \(time)"
        case ("*", "*", "1-5"): return "Weekdays at \(time)"
        case ("1", "*", "*"): return "Monthly on the 1st at \(time)"
        case ("*", "*", let days):
            guard let text = weekdaysText(days) else { return nil }
            return "\(text) at \(time)"
        default: return nil
        }
    }

    /// The day-of-week field in words: one day ("Weekly on Monday"), a range ("Monday to Wednesday"), a list
    /// ("Weekly on Monday, Wednesday and Friday"), the weekend, or every day; `nil` for anything else.
    private static func weekdaysText(_ field: String) -> String? {
        if let day = number(field, in: 0...7) { return "Weekly on \(weekdayNames[day % 7])" }
        let range = field.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        if range.count == 2, let first = number(range[0], in: 0...7), let last = number(range[1], in: 0...7), first < last {
            if last - first == 6 { return "Daily" }
            return "\(weekdayNames[first % 7]) to \(weekdayNames[last % 7])"
        }
        let list = field.split(separator: ",", omittingEmptySubsequences: false).map { number(String($0), in: 0...7) }
        guard list.count >= 2, !list.contains(nil) else { return nil }
        let days = Set(list.compactMap { $0.map { $0 % 7 } }).sorted()
        guard days.count == list.count else { return nil }
        if days == [0, 6] { return "Weekends" }
        let names = days.map { weekdayNames[$0] }
        return "Weekly on \(names.dropLast().joined(separator: ", ")) and \(names[names.count - 1])"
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

/// Date math of the job rows; the app words it.
public enum CronTiming {
    /// How late a due job may be before it counts as overdue (the scheduler ticks within seconds).
    public static let overdueGrace: TimeInterval = 120

    /// Where a job's next run stands.
    public enum NextRun: Hashable, Sendable {
        case running
        /// Due more than `overdueGrace` ago.
        case overdue(since: Date)
        case upcoming(Date)
    }

    /// The next run of an active job; `nil` for a job that will not run on its own.
    public static func nextRun(for job: CronJob, now: Date) -> NextRun? {
        guard job.phase == .active, let next = job.nextRunAt else { return nil }
        if job.isRunning { return .running }
        if next < now.addingTimeInterval(-overdueGrace) { return .overdue(since: next) }
        return .upcoming(next)
    }
}
