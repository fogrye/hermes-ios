import Foundation

// Scheduled jobs ("crons") as `/api/cron/*` serves them (Hermes Agent 0.22.7). Everything here is pure data and decoding.

// MARK: - Dates

/// The job store writes ISO-8601 with a UTC offset and microseconds (`2026-11-06T09:00:00+01:00`,
/// `2026-11-05T23:01:17.262338+01:00`); older rows may be naive (local time) or unix seconds.
public enum CronDate {
    public static func parse(_ raw: String, timeZone: TimeZone = .current) -> Date? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // The parser wants exactly milliseconds: cut or pad the fraction.
        if let dot = text.firstIndex(of: ".") {
            let after = text.index(after: dot)
            let digits = text[after...].prefix(while: \.isNumber)
            if !digits.isEmpty {
                let milliseconds = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
                text = String(text[..<after]) + milliseconds + String(text[digits.endIndex...])
            }
        }
        guard let separator = text.firstIndex(where: { $0 == "T" || $0 == " " }) else {
            // A bare date is midnight local time.
            return parse(text + "T00:00:00", timeZone: timeZone)
        }
        if text[separator] == " " { text.replaceSubrange(separator...separator, with: "T") }
        let timePart = text[text.index(after: separator)...]
        if let zone = timePart.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) {
            let offset = String(timePart[zone])
            if !offset.contains(":") {
                text = String(text[..<zone.lowerBound]) + offset.prefix(3) + ":" + offset.suffix(2)
            }
        } else if !text.hasSuffix("Z") {
            text += offsetText(for: timeZone, at: nil)
        }
        let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: text.contains("."))
        return try? style.parse(text)
    }

    private static func offsetText(for timeZone: TimeZone, at date: Date?) -> String {
        let seconds = timeZone.secondsFromGMT(for: date ?? Date())
        let sign = seconds < 0 ? "-" : "+"
        let magnitude = abs(seconds)
        return String(format: "%@%02d:%02d", sign, magnitude / 3600, magnitude % 3600 / 60)
    }

    /// A timestamp as the server sends it: an ISO string or unix seconds.
    static func decode<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> Date? {
        if let text = try? container.decodeIfPresent(String.self, forKey: key) { return parse(text) }
        if let seconds = try? container.decodeIfPresent(Double.self, forKey: key), seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }
}

// MARK: - Job

public struct CronSchedule: Hashable, Sendable, Decodable {
    /// `cron`, `interval`, `once`, …
    public var kind: String?
    public var expression: String?
    public var display: String?
    /// Interval jobs.
    public var minutes: Int?

    public init(kind: String? = nil, expression: String? = nil, display: String? = nil, minutes: Int? = nil) {
        self.kind = kind
        self.expression = expression
        self.display = display
        self.minutes = minutes
    }

    enum CodingKeys: String, CodingKey {
        case kind, display, minutes
        case expression = "expr"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        expression = try? c.decodeIfPresent(String.self, forKey: .expression)
        display = try? c.decodeIfPresent(String.self, forKey: .display)
        minutes = try? c.decodeIfPresent(Int.self, forKey: .minutes)
    }
}

/// One attempt of the job's execution ledger (`latest_execution` / `live_execution`).
public struct CronExecution: Hashable, Sendable, Decodable {
    public var id: String
    /// `claimed`, `running`, `completed`, `failed`, `cancelled`, `missed`, …
    public var status: String?
    public var claimedAt: Date?
    public var error: String?

    public init(id: String, status: String? = nil, claimedAt: Date? = nil, error: String? = nil) {
        self.id = id
        self.status = status
        self.claimedAt = claimedAt
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case id, status, error
        case claimedAt = "claimed_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        claimedAt = CronDate.decode(c, .claimedAt)
        error = (try? c.decodeIfPresent(String.self, forKey: .error)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct CronJob: Hashable, Sendable, Identifiable, Decodable {
    public enum LastStatus: Hashable, Sendable {
        case ok, error, cancelled, running
    }

    /// Where the job sits in the list.
    public enum Phase: Int, Hashable, Sendable, CaseIterable {
        case active, paused, completed
    }

    public var id: String
    public var name: String?
    public var prompt: String
    public var schedule: CronSchedule?
    public var scheduleDisplay: String?
    public var enabled: Bool
    /// `scheduled`, `running`, `paused`, `completed`, `error`, … (`enabled` is the switch, this is the lifecycle).
    public var state: String
    public var deliver: String
    public var model: String?
    public var provider: String?
    public var script: String?
    public var noAgent: Bool
    /// `nil` = the server's default policy.
    public var catchUp: Bool?
    public var nextRunAt: Date?
    public var lastRunAt: Date?
    public var lastStatusText: String?
    public var lastError: String?
    public var latestExecution: CronExecution?
    public var liveExecution: CronExecution?
    /// The agent (profile) owning the job; `nil` is the default agent.
    public var profile: String?

    public init(
        id: String,
        name: String? = nil,
        prompt: String = "",
        schedule: CronSchedule? = nil,
        scheduleDisplay: String? = nil,
        enabled: Bool = true,
        state: String = "scheduled",
        deliver: String = "local",
        model: String? = nil,
        provider: String? = nil,
        script: String? = nil,
        noAgent: Bool = false,
        catchUp: Bool? = nil,
        nextRunAt: Date? = nil,
        lastRunAt: Date? = nil,
        lastStatusText: String? = nil,
        lastError: String? = nil,
        latestExecution: CronExecution? = nil,
        liveExecution: CronExecution? = nil,
        profile: String? = nil
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.schedule = schedule
        self.scheduleDisplay = scheduleDisplay
        self.enabled = enabled
        self.state = state
        self.deliver = deliver
        self.model = model
        self.provider = provider
        self.script = script
        self.noAgent = noAgent
        self.catchUp = catchUp
        self.nextRunAt = nextRunAt
        self.lastRunAt = lastRunAt
        self.lastStatusText = lastStatusText
        self.lastError = lastError
        self.latestExecution = latestExecution
        self.liveExecution = liveExecution
        self.profile = profile
    }

    enum CodingKeys: String, CodingKey {
        case id, name, prompt, schedule, enabled, state, deliver, model, provider, script, profile
        case scheduleDisplay = "schedule_display"
        case noAgent = "no_agent"
        case catchUp = "catch_up"
        case nextRunAt = "next_run_at"
        case lastRunAt = "last_run_at"
        case lastStatus = "last_status"
        case lastError = "last_error"
        case latestExecution = "latest_execution"
        case liveExecution = "live_execution"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = Self.text(c, .name)
        prompt = (try? c.decodeIfPresent(String.self, forKey: .prompt)) ?? ""
        schedule = try? c.decodeIfPresent(CronSchedule.self, forKey: .schedule)
        scheduleDisplay = Self.text(c, .scheduleDisplay)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        state = Self.text(c, .state) ?? "scheduled"
        deliver = Self.text(c, .deliver) ?? "local"
        model = Self.text(c, .model)
        provider = Self.text(c, .provider)
        script = Self.text(c, .script)
        noAgent = c.flexibleBool(.noAgent)
        catchUp = try? c.decodeIfPresent(Bool.self, forKey: .catchUp)
        nextRunAt = CronDate.decode(c, .nextRunAt)
        lastRunAt = CronDate.decode(c, .lastRunAt)
        lastStatusText = Self.text(c, .lastStatus)
        lastError = Self.text(c, .lastError)
        latestExecution = try? c.decodeIfPresent(CronExecution.self, forKey: .latestExecution)
        liveExecution = try? c.decodeIfPresent(CronExecution.self, forKey: .liveExecution)
        profile = ProfileScope.normalized(try? c.decodeIfPresent(String.self, forKey: .profile))
    }

    private static func text(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        (try? c.decodeIfPresent(String.self, forKey: key)).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Derived

    /// The name, else the first line of the prompt, else the script.
    public var displayName: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        let firstLine = prompt.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
        if let firstLine, !firstLine.isEmpty { return firstLine }
        if let script, !script.isEmpty { return script }
        return "Untitled job"
    }

    public var isPaused: Bool { state == "paused" || !enabled }
    public var isCompleted: Bool { state == "completed" }
    /// The scheduler holds a live attempt (or says it is running).
    public var isRunning: Bool { liveExecution != nil || state == "running" }
    public var isScriptOnly: Bool { noAgent }

    public var phase: Phase {
        if isCompleted { return .completed }
        return isPaused ? .paused : .active
    }

    public var lastStatus: LastStatus? {
        if isRunning { return .running }
        switch lastStatusText?.lowercased() {
        case "ok", "success", "completed", "complete": return .ok
        case "error", "failed", "failure": return .error
        case "cancelled", "canceled": return .cancelled
        case "running": return .running
        default: return nil
        }
    }

    /// "Every 2 hours", "Weekdays at 9:00": the humanised schedule, else the server's own text.
    public var scheduleText: String {
        if let expression = schedule?.expression, let text = CronSchedulePreset.humanized(expression) { return text }
        if schedule?.kind == "interval", let minutes = schedule?.minutes { return CronSchedulePreset.humanizedInterval(minutes: minutes) }
        return scheduleDisplay ?? schedule?.display ?? schedule?.expression ?? "No schedule"
    }

    /// The expression the editor starts from.
    public var scheduleExpression: String {
        schedule?.expression ?? scheduleDisplay ?? schedule?.display ?? ""
    }

    /// The error worth showing for the last run (the job's, else the ledger's).
    public var failureText: String? {
        lastError ?? (latestExecution?.status == "failed" ? latestExecution?.error : nil)
    }
}

// MARK: - Runs

public enum CronRunStatus: Hashable, Sendable {
    case running, completed, failed, cancelled, missed, unknown
}

/// One row of `GET /api/cron/jobs/{id}/runs`: an agent run (an ordinary `source: cron` session) or a script-only /
/// ledger-only fire (`source: cron_output`, no transcript).
public struct CronRun: Hashable, Sendable, Identifiable {
    public var session: SessionSummary
    public var endedAt: Date?
    public var endReason: String?
    public var schedulerOwned: Bool
    public var executionID: String?
    /// The job's ledger outcome for this run, when the session list can't tell (the server ends a failed run's session as `cron_complete`).
    public var ledgerStatus: CronRunStatus?

    public var id: String { session.id }
    /// Script-only and ledger-only rows have no transcript to open.
    public var hasTranscript: Bool { session.source != CronSource.output }
    public var startedAt: Date? { session.startedAt }

    public init(
        session: SessionSummary, endedAt: Date? = nil, endReason: String? = nil, schedulerOwned: Bool = false, executionID: String? = nil
    ) {
        self.session = session
        self.endedAt = endedAt
        self.endReason = endReason
        self.schedulerOwned = schedulerOwned
        self.executionID = executionID
    }

    /// The run's own status prefix (`COMPLETED · …`): the server writes the ledger outcome there.
    private var titleParts: (status: CronRunStatus, rest: String)? {
        guard let title = session.title, let range = title.range(of: " · ") else { return nil }
        let status: CronRunStatus
        switch title[..<range.lowerBound] {
        case "COMPLETED": status = .completed
        case "FAILED": status = .failed
        case "CANCELLED": status = .cancelled
        case "MISSED": status = .missed
        default: return nil
        }
        return (status, String(title[range.upperBound...]))
    }

    public var status: CronRunStatus {
        if let ledgerStatus { return ledgerStatus }
        if let status = titleParts?.status { return status }
        if endedAt == nil { return session.isActive || schedulerOwned ? .running : .unknown }
        switch endReason {
        case "cron_complete": return .completed
        case nil: return .unknown
        default: return .failed
        }
    }

    public var isRunning: Bool { status == .running }

    /// The same run with the job's own last outcome when this is that run (ledger id, else the same start within a minute).
    public func reconciled(with job: CronJob) -> Self {
        guard status == .completed, let last = job.lastStatus, last == .error || last == .cancelled else { return self }
        let sameRun: Bool
        if let executionID, let latest = job.latestExecution?.id {
            sameRun = executionID == latest
        } else if let started = startedAt, let lastRun = job.lastRunAt {
            sameRun = abs(started.timeIntervalSince(lastRun)) < 60
        } else {
            sameRun = false
        }
        guard sameRun else { return self }
        var run = self
        run.ledgerStatus = last == .error ? .failed : .cancelled
        return run
    }

    /// The row's title without the status prefix.
    public var title: String? { titleParts?.rest ?? session.title }

    /// What the run produced, as far as the list reveals: the preview (script output, or the error of a failed fire).
    public var output: String? {
        guard let preview = session.preview?.trimmingCharacters(in: .whitespacesAndNewlines), !preview.isEmpty else { return nil }
        return preview
    }

    /// Wall time of a finished agent run.
    public var duration: TimeInterval? {
        guard hasTranscript, let started = session.startedAt, let endedAt, endedAt > started else { return nil }
        return endedAt.timeIntervalSince(started)
    }
}

extension CronRun: Decodable {
    enum CodingKeys: String, CodingKey {
        case endedAt = "ended_at"
        case endReason = "end_reason"
        case schedulerOwned = "scheduler_owned"
        case executionID = "cron_execution_id"
    }

    public init(from decoder: any Decoder) throws {
        session = try SessionSummary(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        endedAt = c.unixDate(.endedAt)
        endReason = try? c.decodeIfPresent(String.self, forKey: .endReason)
        schedulerOwned = c.flexibleBool(.schedulerOwned)
        executionID = try? c.decodeIfPresent(String.self, forKey: .executionID)
    }
}

/// Session sources of cron-produced rows.
public enum CronSource {
    public static let session = "cron"
    public static let output = "cron_output"
    /// Chats lists leave these out (the jobs' run history shows them), as Desktop's `recents` slice does.
    public static let excludedFromChats = [session, output]

    public static func isCron(_ source: String?) -> Bool {
        source == session || source == output
    }
}

// MARK: - Delivery targets, cancel, blueprints

/// One entry of `GET /api/cron/delivery-targets`.
public struct CronDeliveryTarget: Hashable, Sendable, Identifiable, Decodable {
    public var id: String
    public var name: String
    /// The target has a home channel to deliver to.
    public var homeTargetSet: Bool

    public init(id: String, name: String? = nil, homeTargetSet: Bool = true) {
        self.id = id
        self.name = name ?? id
        self.homeTargetSet = homeTargetSet
    }

    enum CodingKeys: String, CodingKey {
        case id, name
        case homeTargetSet = "home_target_set"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)).flatMap { $0.isEmpty ? nil : $0 } ?? id
        homeTargetSet = (try? c.decodeIfPresent(Bool.self, forKey: .homeTargetSet)) ?? true
    }

    public static let local = Self(id: "local", name: "Local (save only)")
}

/// `POST /api/cron/jobs/{id}/cancel`.
public struct CronCancelResult: Hashable, Sendable, Decodable {
    public var cancelled: Bool
    public var detail: String?
    public var executionID: String?

    public init(cancelled: Bool, detail: String? = nil, executionID: String? = nil) {
        self.cancelled = cancelled
        self.detail = detail
        self.executionID = executionID
    }

    enum CodingKeys: String, CodingKey {
        case cancelled, detail
        case executionID = "execution_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cancelled = (try? c.decodeIfPresent(Bool.self, forKey: .cancelled)) ?? false
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
        executionID = try? c.decodeIfPresent(String.self, forKey: .executionID)
    }
}

/// An entry of `GET /api/cron/blueprints`: a form schema the server turns into a job.
public struct CronBlueprint: Hashable, Sendable, Identifiable, Decodable {
    public struct Field: Hashable, Sendable, Identifiable, Decodable {
        public enum Kind: String, Hashable, Sendable {
            case text, time, weekdays, `enum`
        }

        public var name: String
        public var kind: Kind
        public var label: String
        public var defaultValue: String
        public var options: [String]
        public var optional: Bool
        public var help: String?
        public var id: String { name }

        public init(
            name: String,
            kind: Kind,
            label: String,
            defaultValue: String = "",
            options: [String] = [],
            optional: Bool = false,
            help: String? = nil
        ) {
            self.name = name
            self.kind = kind
            self.label = label
            self.defaultValue = defaultValue
            self.options = options
            self.optional = optional
            self.help = help
        }

        enum CodingKeys: String, CodingKey {
            case name, label, options, optional, help
            case kind = "type"
            case defaultValue = "default"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            kind = (try? c.decodeIfPresent(String.self, forKey: .kind)).flatMap(Kind.init(rawValue:)) ?? .text
            label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? name
            // Defaults arrive as strings; numeric enums may arrive as numbers.
            switch try? c.decodeIfPresent(JSONValue.self, forKey: .defaultValue) {
            case let .string(text)?: defaultValue = text
            case let .number(number)?: defaultValue = number == number.rounded() ? String(Int(number)) : String(number)
            default: defaultValue = ""
            }
            options = (try? c.decodeIfPresent([String].self, forKey: .options)) ?? []
            optional = (try? c.decodeIfPresent(Bool.self, forKey: .optional)) ?? false
            help = (try? c.decodeIfPresent(String.self, forKey: .help)).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    public var key: String
    public var title: String
    public var description: String
    public var category: String
    public var fields: [Field]
    /// The schedule with `{slots}` still in it.
    public var scheduleHuman: String?
    public var id: String { key }

    public init(
        key: String, title: String, description: String = "", category: String = "", fields: [Field] = [], scheduleHuman: String? = nil
    ) {
        self.key = key
        self.title = title
        self.description = description
        self.category = category
        self.fields = fields
        self.scheduleHuman = scheduleHuman
    }

    enum CodingKeys: String, CodingKey {
        case key, title, description, category, fields, scheduleHuman
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? key
        description = (try? c.decodeIfPresent(String.self, forKey: .description)) ?? ""
        category = (try? c.decodeIfPresent(String.self, forKey: .category)) ?? ""
        fields = (try? c.decodeIfPresent([Field].self, forKey: .fields)) ?? []
        scheduleHuman = try? c.decodeIfPresent(String.self, forKey: .scheduleHuman)
    }

    /// The field values the form starts with.
    public var defaultValues: [String: String] {
        Dictionary(fields.map { ($0.name, $0.defaultValue) }, uniquingKeysWith: { first, _ in first })
    }
}
