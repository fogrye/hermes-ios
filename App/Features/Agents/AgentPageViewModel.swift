import Foundation
import HermesCore
import Observation
import UIKit

/// One agent's page: header (name, title, description, avatar), model and reasoning, instructions, skills, tools, look in
/// Bots and delete. The same screen for every agent; only the default one cannot be deleted.
///
/// The model lives as long as the signed-in session (`AppSession.agentPage(named:)`), so reopening the page shows what it
/// last knew at once while the facts are refreshed silently (stale-while-revalidate). Every edit shows at once and is
/// undone with a toast when the server refuses it.
@MainActor
@Observable
final class AgentPageViewModel {
    let name: String

    // MARK: Loaded facts

    private(set) var details: ProfileDescription?
    private(set) var skills: [SkillInfo]?
    private(set) var disabledSkills: Set<String> = []
    private(set) var toolsets: [ProfileToolset]?
    private(set) var modelInfo: ModelInfo?
    private(set) var reasoning: ReasoningEffort?
    /// True once the first load finished (answered or not): rows still without a value then show "—", not a placeholder.
    private(set) var hasLoaded = false

    // MARK: Model

    let catalog: ModelCatalog
    let filter: ModelFilterStore
    var isPickingModel = false
    private(set) var isSavingModel = false
    /// A guarded model awaiting the user's agreement (the alert shows its message).
    var modelConfirmation: ModelControls.Confirmation?
    /// One-shot failure text of the last model change.
    var modelError: String?

    // MARK: Delete

    var isConfirmingDelete = false
    private(set) var isDeleting = false
    var deleteError: String?
    /// Set once the agent is gone; the screen leaves.
    private(set) var isDeleted = false

    private(set) var isUpdatingAvatar = false
    var toast: ToastMessage?

    // MARK: Dependencies

    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let dashboard: any DashboardServicing
    @ObservationIgnored private let bots: BotsViewModel
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let staleAfter: TimeInterval
    /// Called once the agent was deleted (the session drops this page and refreshes its lists).
    @ObservationIgnored var onDeleted: ((String) -> Void)?
    /// Called after the agent's default model changed (the session refreshes what other screens derive from it).
    @ObservationIgnored var onModelChanged: (() -> Void)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var lastLoadedAt: Date?
    /// Skill / toolset changes whose request is still out: a refetch must not overwrite what the user just set.
    @ObservationIgnored private var pendingSkillChanges = 0
    @ObservationIgnored private var pendingToolsetChanges = 0
    @ObservationIgnored private var writeChain: Task<Void, Never> = Task {}
    @ObservationIgnored private var reasoningGeneration = 0

    init(
        name: String,
        gateway: any GatewayServicing,
        dashboard: any DashboardServicing,
        bots: BotsViewModel,
        catalog: ModelCatalog,
        filter: ModelFilterStore,
        now: @escaping () -> Date = Date.init,
        staleAfter: TimeInterval = 30
    ) {
        self.name = name
        self.gateway = gateway
        self.dashboard = dashboard
        self.bots = bots
        self.catalog = catalog
        self.filter = filter
        self.now = now
        self.staleAfter = staleAfter
    }

    // MARK: Derived

    /// The agent's row of the Bots list (look, description, avatar): the screen's header reads it, so an edit made here
    /// shows in every list at the same moment.
    var bot: BotProfile? { bots.bot(named: name) }
    var isDefault: Bool { bot?.isDefault ?? (name == "default") }
    var title: String { bot?.title ?? (isDefault ? "Hermes" : name) }
    var handle: String { "@\(name)" }
    var agentDescription: String { bot?.description ?? details?.description ?? "" }
    var colorHex: String? { bot?.meta?.color }
    var isPinned: Bool { bot?.meta?.pinned ?? false }
    var isHidden: Bool { bot?.meta?.hidden ?? false }
    var avatar: UIImage? { bots.avatarImage(named: name) }
    var hasPhoto: Bool { avatar != nil }
    /// The scope of REST requests about this agent.
    var scope: String? { ProfileScope.normalized(name) }

    var modelName: String? { modelInfo?.model.flatMap { $0.isEmpty ? nil : $0 } }
    var modelProvider: String? { modelInfo?.provider.flatMap { $0.isEmpty ? nil : $0 } }
    var modelTitle: String? { modelName.map(ModelDisplayName.displayName) }
    var modelSelection: CurrentModel { CurrentModel(provider: modelProvider, model: modelName) }
    var contextLength: String? {
        modelInfo?.effectiveContextLength.flatMap { $0 > 0 ? "\($0.formatted()) tokens" : nil }
    }

    /// Reasoning is offered unless the catalog says the agent's model cannot reason.
    var supportsReasoning: Bool { modelCapabilities?.reasoning ?? true }

    /// The levels the picker offers: "Off" unless the model cannot run without thinking, plus the current level.
    var reasoningLevels: [ReasoningEffort] {
        let canDisable = modelCapabilities?.canDisableReasoning != false
        return (canDisable ? [.none] : []) + ReasoningEffort.selectable + (reasoning == .ultra ? [.ultra] : [])
    }

    private var modelCapabilities: ModelCapabilities? {
        guard let model = modelName, let options = catalog.options(for: scope) else { return nil }
        return ModelPickerContent.capabilities(in: options, provider: modelProvider, model: model)
    }

    var instructionsPreview: String? {
        details?.soul.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.allSatisfy { $0 == "#" } }
            .map { $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
    }

    var enabledSkillCount: Int? { skills.map { $0.count { !disabledSkills.contains($0.name) } } }
    var enabledToolsetCount: Int? { toolsets.map { $0.count(where: \.enabled) } }

    // MARK: Loading

    /// Fetches everything the page shows (each request fails independently; whatever answered is shown). A load already
    /// in flight is joined, and keeps going when the screen that asked for it disappears.
    func load() async {
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await fetch()
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    /// For the page's appearance: values already shown stay and are refreshed silently when older than `staleAfter`.
    func revalidate() async {
        if let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < staleAfter { return }
        await load()
    }

    private func fetch() async {
        let name = name, scope = scope
        async let described = try? gateway.describeProfile(name: name)
        async let skillList = try? dashboard.skills(profile: scope)
        async let info = try? dashboard.modelInfo(profile: scope)
        async let level = try? gateway.profileReasoning(name: name)
        async let options: Void = catalog.load(profile: scope)
        let (loadedDetails, loadedSkills, loadedInfo, loadedLevel) = await (described, skillList, info, level)
        await options

        if let loadedDetails {
            details = loadedDetails
            if pendingToolsetChanges == 0 { toolsets = loadedDetails.toolsets }
        }
        if let loadedSkills { skills = loadedSkills }
        if pendingSkillChanges == 0, loadedDetails != nil || loadedSkills != nil {
            disabledSkills = (loadedDetails?.disabledSkills ?? []).union(loadedSkills?.filter { !$0.enabled }.map(\.name) ?? [])
        }
        modelInfo = loadedInfo ?? modelInfo
        reasoning = loadedLevel ?? reasoning
        hasLoaded = true
        lastLoadedAt = now()
    }

    // MARK: Header: title and description

    /// The name shown in the Bots list. Empty falls back to the profile's own name.
    func commitTitle(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (bot?.meta?.title ?? "") else { return }
        await saveLook(
            ["title": trimmed.isEmpty ? .null : .string(trimmed)], failure: "Couldn't rename the agent",
            edit: { $0.title = trimmed.isEmpty ? nil : trimmed }
        )
    }

    func commitDescription(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = agentDescription
        guard trimmed != previous else { return }
        bots.applyLocally(name) { bot in
            bot.description = trimmed.isEmpty ? nil : trimmed
            if bot.meta?.description != nil { bot.meta?.description = trimmed.isEmpty ? nil : trimmed }
        }
        let carriesMetaDescription = bot?.rawMeta?["description"] != nil
        await enqueue { [self] in
            do {
                let result = try await gateway.configureProfile(name: name, changes: ProfileChanges(description: trimmed))
                guard result.applied.description == true else { throw SaveRefused() }
                if carriesMetaDescription {
                    _ = try? await BotMetaWriter(gateway: gateway).write(profile: name, changes: ["description": .string(trimmed)])
                }
                await bots.refresh()
            } catch {
                toast = .error("Couldn't save the description. \(Self.reason(error))")
                await bots.refresh()
            }
        }
    }

    // MARK: Look in Bots

    func setColor(_ hex: String?) async {
        guard hex != colorHex else { return }
        await saveLook(
            ["color": hex.map { .string($0) } ?? .null, "custom": .bool(true)], failure: "Couldn't change the color",
            edit: { meta in
                meta.color = hex
                meta.custom = true
            }
        )
    }

    /// Every section of the Bots tab, in order.
    var sections: [BotSection] { bots.sections.sections }

    func createSectionAndFile(named name: String) async {
        await bots.createSection(named: name, filing: [self.name])
    }

    /// The agent's look as every list draws it.
    var look: AvatarLook { bot.map { AvatarLook($0) } ?? AvatarLook(shape: .circle, color: nil, seed: name) }
    /// The shape stored in the agent's metadata (`nil`: Desktop's default for the name).
    var shape: AvatarShape { AvatarShape(wire: bot?.meta?.shape, name: name) }
    var emoji: String? { bot?.meta?.emoji }
    /// The section the agent is filed under, when it still exists.
    var section: BotSection? { bot?.meta?.sectionID.flatMap { bots.sections.section(id: $0) } }

    func setShape(_ shape: AvatarShape) async {
        let wire = shape.wire
        guard wire != bot?.meta?.shape else { return }
        await saveLook(
            ["shape": .string(wire), "custom": .bool(true)], failure: "Couldn't change the shape",
            edit: { meta in
                meta.shape = wire
                meta.custom = true
            }
        )
    }

    /// A short emoji instead of the initials (`nil` or blank: back to the initials).
    func setEmoji(_ text: String?) async {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.flatMap { $0.isEmpty ? nil : String($0.prefix(1)) }
        guard value != emoji else { return }
        await saveLook(
            ["emoji": value.map { .string($0) } ?? .null, "custom": .bool(true)], failure: "Couldn't change the emoji",
            edit: { meta in
                meta.emoji = value
                meta.custom = true
            }
        )
    }

    func setSection(_ section: BotSection?) async {
        await bots.file([name], under: section)
    }

    func setPinned(_ pinned: Bool) async {
        guard pinned != isPinned else { return }
        await saveLook(
            ["pinned": .bool(pinned)], failure: "Couldn't \(pinned ? "pin" : "unpin") the agent", edit: { $0.pinned = pinned }
        )
    }

    func setHidden(_ hidden: Bool) async {
        guard hidden != isHidden else { return }
        await saveLook(
            ["hidden": .bool(hidden)], failure: "Couldn't \(hidden ? "hide" : "show") the agent", edit: { $0.hidden = hidden }
        )
    }

    /// Stores a new profile picture (already downscaled to at most 2 MB) and marks the look as a photo.
    func setPhoto(_ data: Data, mimeType: String) async {
        isUpdatingAvatar = true
        defer { isUpdatingAvatar = false }
        do {
            try await gateway.setProfileAvatar(name: name, imageData: data, mimeType: mimeType)
        } catch {
            toast = .error("Couldn't set the photo. \(Self.reason(error))")
            return
        }
        await bots.setAvatar(data, for: name)
        await saveLook(
            ["imageKind": .string("photo")], failure: "Couldn't save the photo", hasAvatar: true,
            edit: { meta in
                meta.imageKind = "photo"
                meta.image = nil
            }
        )
    }

    func removePhoto() async {
        isUpdatingAvatar = true
        defer { isUpdatingAvatar = false }
        do {
            try await gateway.clearProfileAvatar(name: name)
        } catch {
            toast = .error("Couldn't remove the photo. \(Self.reason(error))")
            return
        }
        await bots.setAvatar(nil, for: name)
        await saveLook(
            ["imageKind": .string("shape")], failure: "Couldn't save the change", hasAvatar: false,
            edit: { meta in
                meta.imageKind = "shape"
                meta.image = nil
            }
        )
    }

    /// Shows `edit` at once, writes `changes` into `ui_meta` (read, merge, compare-and-set; see `BotMetaWriter`) and
    /// reloads the row from the server, which also undoes the edit when it did not land.
    private func saveLook(
        _ changes: [String: JSONValue], failure: String, hasAvatar: Bool? = nil, edit: (inout BotMeta) -> Void
    ) async {
        bots.applyLocally(name) { bot in
            var meta = bot.meta ?? BotMeta()
            edit(&meta)
            bot.meta = meta
            if let hasAvatar { bot.hasAvatar = hasAvatar }
        }
        await enqueue { [self] in
            do {
                switch try await BotMetaWriter(gateway: gateway).write(profile: name, changes: changes) {
                case .saved: break
                case .rejected: toast = .error("\(failure). Hermes did not store the change.")
                case .conflicted: toast = .error("\(failure). It was changed elsewhere at the same time; try again.")
                }
            } catch {
                toast = .error("\(failure). \(Self.reason(error))")
            }
            await bots.refresh()
        }
    }

    /// Writes of one agent run one after the other (each one reads the revision the previous one left).
    private func enqueue(_ body: @escaping @MainActor () async -> Void) async {
        let previous = writeChain
        let task = Task { @MainActor in
            await previous.value
            await body()
        }
        writeChain = task
        await task.value
    }

    // MARK: Model and reasoning

    /// Sets the agent's default model for NEW chats (`profiles.configure`). A guarded model asks first:
    /// `modelConfirmation` is set and `confirmModel()` resends it.
    func pickModel(_ selection: ModelSelection, confirmExpensive: Bool = false) async {
        guard !isSavingModel else { return }
        isSavingModel = true
        defer { isSavingModel = false }
        modelError = nil
        do {
            let result = try await gateway.configureProfile(
                name: name, changes: ProfileChanges(model: selection, confirmExpensiveModel: confirmExpensive)
            )
            if result.confirmMessage != nil {
                if confirmExpensive {
                    modelError = "The server asked for confirmation again. The model was not changed."
                } else {
                    modelConfirmation = ModelControls.Confirmation(message: result.confirmMessage ?? "", selection: selection)
                }
                return
            }
            guard result.applied.model == true else {
                modelError = "Hermes did not change the model."
                return
            }
            modelInfo = ModelInfo(model: selection.model, provider: selection.provider, effectiveContextLength: nil)
            let scope = scope
            async let info = try? dashboard.modelInfo(profile: scope)
            async let options: Void = catalog.load(profile: scope, force: true)
            modelInfo = await info ?? modelInfo
            await options
            await bots.refresh()
            onModelChanged?()
        } catch {
            modelError = "Couldn't change the model. \(Self.reason(error))"
        }
    }

    /// The user agreed to `pending`, the confirmation the alert was showing (SwiftUI clears `modelConfirmation` as the
    /// button is tapped, so the stored value can be gone by the time the action runs).
    func confirmModel(_ pending: ModelControls.Confirmation) async {
        if modelConfirmation?.id == pending.id { modelConfirmation = nil }
        await pickModel(pending.selection, confirmExpensive: true)
    }

    /// The default reasoning level of the agent's new chats (`config.set reasoning`, scoped to the agent).
    func setReasoning(_ effort: ReasoningEffort) async {
        let previous = reasoning
        guard effort != previous else { return }
        reasoning = effort
        reasoningGeneration += 1
        let mine = reasoningGeneration
        do {
            do {
                try await gateway.setProfileReasoning(name: name, effort: effort)
            } catch GatewayError.rpc(code: 4001, message: "invalid_params") {
                // A server with session authority writes a global level only through a session: the config route is the way.
                try await dashboard.setAgentReasoning(name: name, effort: effort)
            }
        } catch {
            // A newer pick has been made meanwhile: it owns the value now.
            if mine == reasoningGeneration { reasoning = previous }
            toast = .error("Couldn't change the reasoning level. \(Self.reason(error))")
        }
    }

    /// Ends a load that is still running (the session is going away).
    func stop() {
        loadTask?.cancel()
        loadTask = nil
    }

    // MARK: Skills and tools

    func isSkillEnabled(_ skill: SkillInfo) -> Bool { !disabledSkills.contains(skill.name) }

    /// Switches one skill on or off. Every call sends the whole set of disabled skills (the server replaces it); a refusal
    /// undoes just this skill.
    func setSkill(_ skill: SkillInfo, enabled: Bool) async {
        guard isSkillEnabled(skill) != enabled else { return }
        if enabled { disabledSkills.remove(skill.name) } else { disabledSkills.insert(skill.name) }
        pendingSkillChanges += 1
        defer { pendingSkillChanges -= 1 }
        let request = disabledSkills.sorted()
        do {
            let result = try await gateway.configureProfile(name: name, changes: ProfileChanges(disabledSkills: request))
            guard result.applied.skills == true else { throw SaveRefused() }
        } catch {
            if disabledSkills.contains(skill.name) == !enabled {
                if enabled { disabledSkills.insert(skill.name) } else { disabledSkills.remove(skill.name) }
            }
            toast = .error("Couldn't \(enabled ? "enable" : "disable") \(skill.name). \(Self.reason(error))")
        }
    }

    /// Switches one toolset on or off; the server replaces the whole selection, so each call sends every enabled one.
    func setToolset(_ toolset: ProfileToolset, enabled: Bool) async {
        guard var current = toolsets, let index = current.firstIndex(where: { $0.name == toolset.name }),
              current[index].enabled != enabled else { return }
        current[index].enabled = enabled
        toolsets = current
        pendingToolsetChanges += 1
        defer { pendingToolsetChanges -= 1 }
        let request = current.filter(\.enabled).map(\.name)
        do {
            let result = try await gateway.configureProfile(name: name, changes: ProfileChanges(enabledToolsets: request))
            guard result.applied.toolsets == true else { throw SaveRefused() }
        } catch {
            if let position = toolsets?.firstIndex(where: { $0.name == toolset.name }), toolsets?[position].enabled == enabled {
                toolsets?[position].enabled = !enabled
            }
            toast = .error("Couldn't \(enabled ? "enable" : "disable") \(toolset.label). \(Self.reason(error))")
        }
    }

    // MARK: Instructions

    func makeInstructionsEditor() -> InstructionsEditorViewModel {
        let editor = InstructionsEditorViewModel(name: name, text: details?.soul ?? "", gateway: gateway, dashboard: dashboard)
        editor.onSaved = { [weak self] text in self?.details?.soul = text }
        return editor
    }

    // MARK: Delete

    func requestDelete() {
        guard !isDefault else { return }
        isConfirmingDelete = true
    }

    /// Deletes the agent. A backend that is still letting go of the directory (`settlement_pending`) counts as deleted.
    func confirmDelete() async {
        guard !isDefault, !isDeleting else { return }
        isConfirmingDelete = false
        isDeleting = true
        defer { isDeleting = false }
        do {
            _ = try await dashboard.deleteProfile(name: name)
            isDeleted = true
            onDeleted?(name)
        } catch {
            deleteError = "Couldn't delete \(title). \(Self.reason(error))"
        }
    }

    // MARK: Helpers

    private struct SaveRefused: Error {}

    private static func reason(_ error: any Error) -> String {
        error is SaveRefused ? "Hermes did not store the change." : ErrorText.describe(error, subject: "agent")
    }
}
