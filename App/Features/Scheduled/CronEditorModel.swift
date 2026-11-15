import Foundation
import HermesCore
import Observation

/// The job editor sheet: a new job (optionally from a blueprint) or an existing one.
@MainActor
@Observable
final class CronEditorModel {
    enum Mode {
        case create
        case edit(CronJob)
    }

    let mode: Mode
    var values: CronEditorValues {
        didSet {
            if values.prompt != oldValue.prompt { promptProblem = nil }
            if values.schedule != oldValue.schedule { scheduleProblem = nil }
        }
    }

    /// The blueprint the new job starts from; its fields replace name, prompt and schedule.
    var blueprint: CronBlueprint? {
        didSet {
            blueprintValues = blueprint?.defaultValues ?? [:]
            errorMessage = nil
        }
    }

    var blueprintValues: [String: String] = [:]
    private(set) var blueprints: [CronBlueprint] = []
    private(set) var targets: [CronDeliveryTarget] = [.local]
    private(set) var isSaving = false
    /// "Prompt is required." — shown under the prompt.
    var promptProblem: String?
    /// "Schedule is required." or the server's verdict on the expression — shown under the schedule.
    var scheduleProblem: String?
    var errorMessage: String?

    let agents: [BotProfile]
    let catalog: ModelCatalog
    let filter: ModelFilterStore
    @ObservationIgnored private let cron: CronViewModel

    init(mode: Mode, cron: CronViewModel, agents: [BotProfile], catalog: ModelCatalog, filter: ModelFilterStore) {
        self.mode = mode
        self.cron = cron
        self.agents = agents
        self.catalog = catalog
        self.filter = filter
        switch mode {
        case .create: values = CronEditorValues()
        case let .edit(job): values = CronEditorValues(job: job)
        }
        // The editor offers Daily / Weekdays / Weekly / Custom: any other preset is edited as its expression.
        if ![.daily, .weekdays, .weekly, .custom].contains(values.schedule.frequency) {
            values.schedule = CronScheduleDraft(frequency: .custom, custom: values.schedule.expression)
        }
    }

    /// The agent the job belongs to (the default one for a job of no agent).
    var selectedAgent: BotProfile? {
        agents.first { $0.name == values.profile } ?? agents.first(where: \.isDefault)
    }

    /// "Mon 08:30": the next time a Daily / Weekdays / Weekly schedule runs; `nil` for an expression this does not read.
    func nextRunText(now: Date = Date(), calendar: Calendar = .current) -> String? {
        let schedule = values.schedule
        let days: Set<Int>
        switch schedule.frequency {
        case .daily: days = Set(1...7)
        case .weekdays: days = Set(2...6)
        case .weekly: days = [2]
        default: return nil
        }
        let start = calendar.startOfDay(for: now)
        for offset in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                  let run = calendar.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: day),
                  run > now, days.contains(calendar.component(.weekday, from: run))
            else { continue }
            let name = calendar.shortWeekdaySymbols[calendar.component(.weekday, from: run) - 1]
            return "\(name) " + String(format: "%02d:%02d", schedule.hour, schedule.minute)
        }
        return nil
    }

    // MARK: Derived

    var job: CronJob? {
        if case let .edit(job) = mode { return job }
        return nil
    }

    var isEditing: Bool { job != nil }
    var isScriptOnly: Bool { job?.isScriptOnly ?? false }
    var title: String { isEditing ? "Edit Job" : "New Job" }
    var saveTitle: String { isEditing ? "Save" : "Create" }

    /// The agent's name for the profile the job belongs to.
    var agentTitle: String {
        guard let profile = values.profile else { return agents.first(where: \.isDefault)?.title ?? "Hermes" }
        return agents.first { $0.name == profile }?.title ?? profile
    }

    /// The delivery targets, plus the job's own when the host no longer lists it.
    var deliverOptions: [CronDeliveryTarget] {
        targets.contains { $0.id == values.deliver } ? targets : targets + [CronDeliveryTarget(id: values.deliver)]
    }

    var modelTitle: String {
        values.model.map { ModelDisplayName.displayName($0.model) } ?? "Server default"
    }

    /// The schedule in words, once it has a plain reading.
    var schedulePreview: String? {
        CronSchedulePreset.humanized(values.schedule.expression)
    }

    // MARK: Loading

    /// Delivery targets of the job's agent, and (for a new job) the blueprints the host offers.
    func load() async {
        let profile = values.profile
        async let loadedTargets = cron.deliveryTargets(profile: profile)
        let loadedBlueprints = isEditing ? [CronBlueprint]() : await cron.blueprints(profile: profile)
        targets = await loadedTargets
        blueprints = loadedBlueprints
        if let selected = blueprint, !blueprints.contains(where: { $0.key == selected.key }) { blueprint = nil }
    }

    /// Another agent: its delivery targets and blueprints, and no model of the previous one.
    func agentChanged() async {
        values.model = nil
        await load()
    }

    // MARK: Saving

    /// Creates or updates the job; `nil` (with the problem shown) when it could not be saved.
    func save() async -> CronJob? {
        guard !isSaving else { return nil }
        promptProblem = nil
        scheduleProblem = nil
        errorMessage = nil
        if blueprint == nil, let problem = values.problem(scriptOnly: isScriptOnly) {
            switch problem {
            case .promptRequired: promptProblem = problem.message
            case .scheduleRequired: scheduleProblem = problem.message
            }
            return nil
        }
        isSaving = true
        defer { isSaving = false }
        do {
            switch mode {
            case .create:
                if let blueprint {
                    return try await cron.instantiate(blueprint, values: blueprintValues, profile: values.profile)
                }
                return try await cron.create(values)
            case let .edit(job):
                return try await cron.update(job, with: values)
            }
        } catch {
            if (error as? AuthError) == .sessionExpired { return nil }
            let failure = CronFailure.from(error)
            if case .schedule = failure {
                scheduleProblem = ErrorText.describe(failure)
            } else {
                errorMessage = ErrorText.describe(failure)
            }
            return nil
        }
    }
}
