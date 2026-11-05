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
        values.model.map { ModelDisplayName.displayName($0.model) } ?? "Default (global model)"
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
