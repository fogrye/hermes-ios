import Foundation

/// What the job editor holds, and the payloads it becomes (Desktop's `cronEditorUpdates` and create call).
public struct CronEditorValues: Hashable, Sendable {
    public enum Problem: Hashable, Sendable {
        case promptRequired
        case scheduleRequired

        public var message: String {
            switch self {
            case .promptRequired: "Prompt is required."
            case .scheduleRequired: "Schedule is required."
            }
        }
    }

    /// The agent (profile) the job belongs to; `nil` is the default agent. Fixed once the job exists.
    public var profile: String?
    public var name: String
    public var prompt: String
    public var schedule: CronScheduleDraft
    /// A delivery target id (`local`, `bot-chat:default`, a platform).
    public var deliver: String
    /// `nil` = the host's default model.
    public var model: ModelSelection?
    /// `nil` = the server's default policy for runs missed while it was off.
    public var catchUp: Bool?

    public init(
        profile: String? = nil,
        name: String = "",
        prompt: String = "",
        schedule: CronScheduleDraft = CronScheduleDraft(),
        deliver: String = "local",
        model: ModelSelection? = nil,
        catchUp: Bool? = nil
    ) {
        self.profile = profile
        self.name = name
        self.prompt = prompt
        self.schedule = schedule
        self.deliver = deliver
        self.model = model
        self.catchUp = catchUp
    }

    public init(job: CronJob) {
        self.init(
            profile: job.profile,
            name: job.name ?? "",
            prompt: job.prompt,
            schedule: CronScheduleDraft(expression: job.scheduleExpression),
            deliver: job.deliver,
            model: job.model.map { ModelSelection(provider: job.provider ?? "", model: $0) },
            catchUp: job.catchUp
        )
    }

    /// The first thing wrong with the values; a script-only job needs no prompt.
    public func problem(scriptOnly: Bool = false) -> Problem? {
        if !scriptOnly, prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .promptRequired }
        if schedule.expression.isEmpty { return .scheduleRequired }
        return nil
    }

    // MARK: Payloads

    /// `POST /api/cron/jobs`: the name only when typed, a model only when chosen, catch-up only when set.
    public func createBody() -> [String: JSONValue] {
        var body: [String: JSONValue] = [
            "prompt": .string(prompt.trimmingCharacters(in: .whitespacesAndNewlines)),
            "schedule": .string(schedule.expression),
            "deliver": .string(deliver),
        ]
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { body["name"] = .string(trimmedName) }
        if let model {
            body["model"] = .string(model.model)
            if !model.provider.isEmpty { body["provider"] = .string(model.provider) }
        }
        if let catchUp { body["catch_up"] = .bool(catchUp) }
        return body
    }

    /// `PUT /api/cron/jobs/{id}` `updates`. Always: deliver, name, schedule. The prompt unless the job is script-only and
    /// the prompt empty. An agent job always sends model and provider (`null` = default, which clears a pin); a
    /// script-only job sends neither. `catch_up` only when it changed.
    public func updates(for job: CronJob) -> [String: JSONValue] {
        var updates: [String: JSONValue] = [
            "deliver": .string(deliver),
            "name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
            "schedule": .string(schedule.expression),
        ]
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !(job.isScriptOnly && trimmedPrompt.isEmpty) { updates["prompt"] = .string(trimmedPrompt) }
        if !job.isScriptOnly {
            updates["model"] = model.map { .string($0.model) } ?? .null
            updates["provider"] = model.flatMap { $0.provider.isEmpty ? nil : JSONValue.string($0.provider) } ?? .null
        }
        if catchUp != job.catchUp { updates["catch_up"] = catchUp.map(JSONValue.bool) ?? .null }
        return updates
    }
}

// MARK: - Errors

/// What went wrong in a cron call, in words for the user. `schedule` belongs under the Schedule field.
public enum CronFailure: Error, Hashable, Sendable {
    case schedule(String)
    case alreadyRunning
    case gone
    case message(String)

    public var text: String {
        switch self {
        case let .schedule(text), let .message(text): text
        case .alreadyRunning: "This job is already running."
        case .gone: "This job no longer exists. It may have been deleted elsewhere."
        }
    }

    /// Maps a failed call: the server's 400 detail strings, 404 and 409.
    public static func from(_ error: any Error) -> Self {
        if let failure = error as? Self { return failure }
        switch error as? DashboardError {
        case .notFound?:
            return .gone
        case .conflict?:
            return .alreadyRunning
        case let .http(status, detail)? where status == 400 || status == 422:
            return from(detail: detail ?? "")
        case let .http(status, _)? where status == 503:
            return .message("The agent's session store is not ready yet. Start its gateway and try again.")
        case let .unreachable(reason)?:
            return .message("Could not reach the server: \(reason)")
        default:
            if let auth = error as? AuthError, auth == .sessionExpired { return .message("Your session ended. Sign in again.") }
            return .message("Something went wrong. Try again.")
        }
    }

    static func from(detail: String) -> Self {
        let firstLine = detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? detail
        if detail.hasPrefix("Invalid schedule") || detail.hasPrefix("Invalid cron") {
            let quoted = firstLine.split(separator: ".", maxSplits: 1).first.map(String.init) ?? firstLine
            return .schedule("\(quoted). Try 0 9 * * *, every 2h or weekdays at 9am.")
        }
        return .message(firstLine.isEmpty ? "The server refused the change." : firstLine)
    }
}

// MARK: - List

public struct CronJobSection: Hashable, Sendable, Identifiable {
    public var phase: CronJob.Phase
    public var jobs: [CronJob]
    public var id: CronJob.Phase { phase }

    public var title: String {
        switch phase {
        case .active: "Active"
        case .paused: "Paused"
        case .completed: "Completed"
        }
    }
}

public enum CronJobList {
    /// Active jobs by next run, paused ones by name, completed ones by last run; empty sections are left out.
    public static func sections(_ jobs: [CronJob], query: String = "") -> [CronJobSection] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = needle.isEmpty ? jobs : jobs.filter { matches($0, needle) }
        return CronJob.Phase.allCases.compactMap { phase in
            let group = matching.filter { $0.phase == phase }.sorted(by: { ordered($0, $1, phase: phase) })
            return group.isEmpty ? nil : CronJobSection(phase: phase, jobs: group)
        }
    }

    public static func matches(_ job: CronJob, _ query: String) -> Bool {
        [job.name, job.prompt, job.scheduleText, job.deliver, job.model, job.profile, job.script]
            .compactMap { $0 }
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private static func ordered(_ lhs: CronJob, _ rhs: CronJob, phase: CronJob.Phase) -> Bool {
        let byName = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
        switch phase {
        case .active:
            if lhs.nextRunAt != rhs.nextRunAt {
                guard let left = lhs.nextRunAt else { return false }
                guard let right = rhs.nextRunAt else { return true }
                return left < right
            }
        case .completed:
            if lhs.lastRunAt != rhs.lastRunAt {
                guard let left = lhs.lastRunAt else { return false }
                guard let right = rhs.lastRunAt else { return true }
                return left > right
            }
        case .paused:
            break
        }
        return byName == .orderedAscending
    }
}
