import Foundation
import HermesCore
import Observation

/// Model, reasoning level and speed of one chat, as the composer pills and the picker show and change them.
///
/// Changes apply at once on screen and are sent to the server (the model pick as a revision-fenced `session.mutate`, the
/// level and speed as session-scoped `config.set` calls); a refusal rolls the screen back.
/// A chat that has no session yet (new chat before its first message) keeps the picks locally and hands them to
/// `session.create` through `overrides`. What the server reports (`session.info`, the session result) is the truth
/// whenever no change of this chat is in flight, with one exception: a pick made while a turn runs. Hermes 1.1.2 keeps
/// naming the model it replaces until that turn has settled, so those reports are ignored (see `replaced`).
@MainActor
@Observable
final class ModelControls {
    /// A line shown above the composer: a heads-up or a failure.
    struct Message: Equatable, Identifiable {
        let id = UUID()
        var text: String
        var isInfo: Bool
    }

    /// A model and its provider, as far as known.
    struct ModelPair: Codable, Equatable {
        var model: String
        var provider: String?
    }

    /// A guarded model the server will only apply once the user agrees to `message`.
    struct Confirmation: Equatable, Identifiable {
        let id = UUID()
        var message: String
        var selection: ModelSelection
    }

    let catalog: ModelCatalog
    let profile: String?

    /// Raw model id (`claude-opus-4-6`, `nous/welcome`) and provider slug; either may be unknown.
    private(set) var model: String?
    private(set) var provider: String?
    /// `nil`: the provider's default level.
    private(set) var reasoning: ReasoningEffort?
    private(set) var fast = false
    /// False for an existing chat until something (the server, or what the chat showed last time) has told its level:
    /// the pill then holds its place with a placeholder instead of showing a default that flips.
    private(set) var isReasoningKnown: Bool
    /// Called with the state worth remembering each time the server (or a confirmed change) set it.
    @ObservationIgnored var onChange: ((Remembered) -> Void)?
    /// Goes away by itself: a heads-up soon (or as the next turn starts), a failure once there was time to read it.
    var message: Message? {
        didSet { expire(message) }
    }
    var confirmation: Confirmation?

    private static let headsUpLifetime = Duration.seconds(4)
    private static let failureLifetime = Duration.seconds(10)

    let filter: ModelFilterStore
    @ObservationIgnored private let gateway: any GatewayServicing
    /// The chat's runtime session id, resuming a stored session when needed; `nil` while the chat has no session yet.
    /// Set by the chat view model right after it exists (the closure refers back to it).
    @ObservationIgnored var resolveRuntime: @MainActor () async throws -> String? = { nil }
    /// Picks made before the chat has a session.
    @ObservationIgnored private var draft = SessionOverrides.none
    @ObservationIgnored private var modelGeneration = 0
    @ObservationIgnored private var reasoningGeneration = 0
    @ObservationIgnored private var fastGeneration = 0
    @ObservationIgnored private var inFlight = 0
    /// The model the server last named or accepted at once: what it goes on running until a deferred pick lands.
    @ObservationIgnored private var serverPair: ModelPair?
    /// While a deferred pick is pending, the model it replaces: a report of it is the running turn's, not news. Over when
    /// the server names anything else, or the turn after the pick begins (then the server's word counts again).
    @ObservationIgnored private var replaced: ModelPair?
    /// `turnsEnded` when the pending pick was made.
    @ObservationIgnored private var pickedAfterTurns = 0
    @ObservationIgnored private var turnsEnded = 0
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(
        catalog: ModelCatalog,
        filter: ModelFilterStore,
        profile: String?,
        gateway: any GatewayServicing,
        model: String? = nil,
        awaitsServerState: Bool = false,
        sleep: @escaping Sleep = Sleeper.real
    ) {
        self.sleep = sleep
        self.filter = filter
        self.catalog = catalog
        self.profile = profile
        self.gateway = gateway
        self.model = model?.isEmpty == true ? nil : model
        isReasoningKnown = !awaitsServerState
    }

    // MARK: Derived state

    var current: CurrentModel { CurrentModel(provider: provider, model: model) }

    /// The catalog's idea of the chat's model, while a model is known and the catalog has loaded.
    var capabilities: ModelCapabilities? {
        guard let model, let options = catalog.options(for: profile) else { return nil }
        return ModelPickerContent.capabilities(in: options, provider: provider, model: model)
    }

    /// Hidden only when the catalog says the model cannot reason (or says nothing and the session reported no level).
    var supportsReasoning: Bool {
        if let capabilities { return capabilities.reasoning }
        return reasoning != nil
    }

    var supportsFast: Bool { capabilities?.fast == true }

    /// "Off" is offered unless the model cannot run without thinking.
    var canDisableReasoning: Bool { capabilities?.canDisableReasoning != false }

    var reasoningLevels: [ReasoningEffort] {
        (canDisableReasoning ? [.none] : []) + ReasoningEffort.selectable + (reasoning == .ultra ? [.ultra] : [])
    }

    /// What the reasoning pill shows: the chat's level, else the server's default.
    var effectiveReasoning: ReasoningEffort { reasoning ?? .default }

    /// Fast mode as shown: only on a model that has it (a switch away from one drops it).
    var showsFast: Bool { fast && (capabilities?.fast ?? true) }

    /// The model's friendly name, with its provider's name while another model the picker lists shares that name
    /// ("Sonnet 4.6 · OpenRouter"); `nil` while no model is known. The header subtitle and the accessibility label.
    var title: String? {
        guard let model, !model.isEmpty else { return nil }
        return ModelPickerContent.qualified(ModelDisplayName.displayName(model), by: providerQualifier)
    }

    /// The text of the model pill; `nil` while no model is known.
    var pillLabel: String? {
        guard let model, !model.isEmpty else { return nil }
        return ModelPickerContent.qualified(ModelDisplayName.pillLabel(model, fastMode: showsFast), by: providerQualifier)
    }

    /// `pillLabel` plus the reasoning level, in the pieces of the composer's model pill: the name, then its details (speed
    /// mode, provider when another provider's model shares the name, reasoning level) written smaller behind a hairline, so
    /// the pill is narrower than the same words joined by " · ". `nil` while no model is known.
    var pillText: ModelPillText? {
        guard let model, !model.isEmpty else { return nil }
        let parts = ModelDisplayName.pillParts(model, fastMode: showsFast)
        var details = [parts.mode, providerQualifier].compactMap { $0 }
        if supportsReasoning, isReasoningKnown { details.append(effectiveReasoning.shortLabel.lowercased()) }
        return ModelPillText(name: parts.name, details: details)
    }

    private var providerQualifier: String? {
        guard let options = catalog.options(for: profile) else { return nil }
        return ModelPickerContent.qualifier(for: current, in: options, preferences: filter.preferences)
    }

    /// Picks the user made before the chat had a session: what `session.create` should start with.
    var overrides: SessionOverrides { draft }

    // MARK: Server truth

    /// A session was created or resumed: its state replaces everything, the local draft has been delivered.
    func adopt(_ live: LiveSession) {
        draft = .none
        guard inFlight == 0 else { return }
        // No turn runs: a pending pick has landed by now, or never will.
        if !live.running { replaced = nil }
        apply(model: live.model, provider: live.provider, reasoning: live.reasoningEffort, fast: live.fast)
    }

    /// `message.complete`: the next `turnStarted` is a new turn, not the one a pick was made in.
    func turnEnded() {
        turnsEnded += 1
    }

    /// `message.start`: the "applies from the next turn" note has served its purpose. A pick still pending from an earlier
    /// turn is no longer waited for, so a server that kept another model is believed.
    func turnStarted() {
        if message?.isInfo == true { message = nil }
        guard replaced != nil, turnsEnded > pickedAfterTurns else { return }
        replaced = nil
        onChange?(remembered)
    }

    /// `session.info`: fields the event carries replace the local state unless a change of this chat is still in flight.
    func adopt(model: String?, provider: String?, reasoningEffort: String?, fast: Bool?) {
        guard inFlight == 0 else { return }
        apply(model: model, provider: provider, reasoning: reasoningEffort, fast: fast)
    }

    /// What the server reports replaces the pair, except where it proves nothing: a missing or `auto` provider never erases
    /// the one we know, and the same model spelled differently (`4.6` for `4-6`) keeps the provider and the id we hold. Any
    /// other model invalidates the provider, which belonged to the old one.
    private func apply(model: String?, provider: String?, reasoning: String?, fast: Bool?) {
        let isStale = repeatsReplaced(model: model, provider: provider)
        let model = isStale ? nil : model
        let reported = isStale ? nil : ModelIdentity.specificProvider(provider)
        if let model, !model.isEmpty {
            let sameModel = self.model.map { ModelIdentity.sameModel($0, model) } == true
            if sameModel, reported == nil, self.provider != nil {
                // A silent report of the model we hold: the pair stands as it is.
            } else {
                if !sameModel { self.provider = nil }
                self.model = model
            }
        }
        if let reported, !(Self.isBareCustom(reported) && self.provider.map(Self.isNamedCustom) == true) { self.provider = reported }
        if let reasoning {
            self.reasoning = ReasoningEffort(serverValue: reasoning)
            isReasoningKnown = true
        }
        if let fast { self.fast = fast }
        if model?.isEmpty == false { serverPair = currentPair }
        onChange?(remembered)
    }

    private var currentPair: ModelPair? { model.map { ModelPair(model: $0, provider: provider) } }

    /// Whether a report still describes the model a pending pick replaces; a report of any other model ends the wait.
    private func repeatsReplaced(model: String?, provider: String?) -> Bool {
        guard let replaced else { return false }
        guard let model, !model.isEmpty else { return true }
        if Self.matches(replaced, model: model, provider: provider) { return true }
        self.replaced = nil
        return false
    }

    /// The same model, and the same provider where both sides name one (a bare `custom` names none).
    private static func matches(_ pair: ModelPair, model: String, provider: String?) -> Bool {
        func named(_ provider: String?) -> String? {
            ModelIdentity.specificProvider(provider).flatMap { isBareCustom($0) ? nil : $0 }
        }
        guard ModelIdentity.sameModel(pair.model, model) else { return false }
        guard let mine = named(pair.provider), let theirs = named(provider) else { return true }
        return mine == theirs
    }

    /// `custom` names no provider of the catalog; `custom:<name>` does.
    private static func isBareCustom(_ provider: String) -> Bool { provider.lowercased() == "custom" }
    private static func isNamedCustom(_ provider: String) -> Bool { provider.lowercased().hasPrefix("custom:") }

    /// What the chat last showed, for the first frame of its next opening.
    struct Remembered: Codable, Equatable {
        var model: String?
        var provider: String?
        /// The server's word for the level (`""` provider default); `nil` while never reported.
        var reasoning: String?
        var fast: Bool
        /// A deferred pick is pending: the model it replaces, so a chat reopened mid-turn keeps showing the pick.
        var replaces: ModelPair?
    }

    var remembered: Remembered {
        Remembered(
            model: model, provider: provider, reasoning: isReasoningKnown ? (reasoning?.rawValue ?? "") : nil, fast: fast,
            replaces: replaced
        )
    }

    /// Shows what the chat last showed before the live session has answered. Never reported back as server truth.
    func seed(_ remembered: Remembered) {
        if let model = remembered.model, !model.isEmpty {
            self.model = model
            provider = ModelIdentity.specificProvider(remembered.provider)
        }
        replaced = remembered.replaces
        pickedAfterTurns = turnsEnded
        serverPair = replaced ?? currentPair
        if let level = remembered.reasoning {
            reasoning = ReasoningEffort(serverValue: level)
            isReasoningKnown = true
        }
        fast = remembered.fast
    }

    // MARK: Intents

    /// Switches the chat's model. `confirmExpensive` answers a `Confirmation`.
    func pick(_ selection: ModelSelection, confirmExpensive: Bool = false) async {
        guard !selection.model.isEmpty else { return }
        modelGeneration += 1
        let mine = modelGeneration
        let before = snapshot
        let turnsBefore = turnsEnded
        model = selection.model
        provider = ModelIdentity.specificProvider(selection.provider)
        message = nil
        inFlight += 1
        defer { inFlight -= 1 }
        do {
            guard let runtimeID = try await resolveRuntime() else {
                if mine == modelGeneration { draft.model = selection }
                return
            }
            let result = try await gateway.setSessionModel(
                runtimeID: runtimeID, provider: selection.provider, model: selection.model, confirmExpensive: confirmExpensive
            )
            guard mine == modelGeneration else { return }
            switch result {
            case let .applied(_, deferred):
                if deferred {
                    let old = serverPair ?? before.model.map { ModelPair(model: $0, provider: before.provider) }
                    // Picking the running model again leaves nothing to wait for.
                    replaced = old.flatMap { Self.matches($0, model: selection.model, provider: selection.provider) ? nil : $0 }
                    pickedAfterTurns = turnsBefore
                } else {
                    replaced = nil
                    serverPair = currentPair
                }
                onChange?(remembered)
                if deferred {
                    let name = title ?? ModelDisplayName.displayName(selection.model)
                    message = Message(text: "\(name) applies from the next turn.", isInfo: true)
                }
            case let .confirmationRequired(text):
                restore(before)
                if confirmExpensive {
                    message = Message(text: "The server asked for confirmation again. The model was not changed.", isInfo: false)
                } else {
                    confirmation = Confirmation(message: text, selection: selection)
                }
            }
        } catch {
            guard mine == modelGeneration else { return }
            restore(before)
            message = Message(text: "Couldn't switch the model. \(ErrorText.describe(error))", isInfo: false)
        }
    }

    /// The user agreed to `confirmation`. The alert hands over the confirmation it was showing: SwiftUI clears the
    /// presenting binding (and with it `self.confirmation`) as the button is tapped, so the stored value can be gone by
    /// the time the action runs.
    func confirmPendingModel(_ confirmation: Confirmation) async {
        if self.confirmation?.id == confirmation.id { self.confirmation = nil }
        await pick(confirmation.selection, confirmExpensive: true)
    }

    func setReasoning(_ effort: ReasoningEffort) async {
        reasoningGeneration += 1
        let mine = reasoningGeneration
        let before = reasoning
        reasoning = effort
        message = nil
        inFlight += 1
        defer { inFlight -= 1 }
        do {
            guard let runtimeID = try await resolveRuntime() else {
                if mine == reasoningGeneration { draft.reasoning = effort }
                return
            }
            try await gateway.setSessionReasoning(runtimeID: runtimeID, effort: effort)
            isReasoningKnown = true
            onChange?(remembered)
        } catch {
            guard mine == reasoningGeneration else { return }
            reasoning = before
            message = Message(text: "Couldn't change the reasoning level. \(ErrorText.describe(error))", isInfo: false)
        }
    }

    func setFast(_ enabled: Bool) async {
        fastGeneration += 1
        let mine = fastGeneration
        let before = fast
        fast = enabled
        message = nil
        inFlight += 1
        defer { inFlight -= 1 }
        do {
            guard let runtimeID = try await resolveRuntime() else {
                if mine == fastGeneration { draft.fast = enabled }
                return
            }
            try await gateway.setSessionFast(runtimeID: runtimeID, enabled: enabled)
            onChange?(remembered)
        } catch {
            guard mine == fastGeneration else { return }
            fast = before
            message = Message(text: "Couldn't change the speed. \(ErrorText.describe(error))", isInfo: false)
        }
    }

    private func expire(_ shown: Message?) {
        expiry?.cancel()
        expiry = nil
        guard let shown else { return }
        let lifetime = shown.isInfo ? Self.headsUpLifetime : Self.failureLifetime
        expiry = Task { [weak self, sleep] in
            do { try await sleep(lifetime) } catch { return }
            if self?.message?.id == shown.id { self?.message = nil }
        }
    }

    // MARK: Rollback

    private struct Snapshot {
        var model: String?
        var provider: String?
    }

    private var snapshot: Snapshot { Snapshot(model: model, provider: provider) }

    private func restore(_ snapshot: Snapshot) {
        model = snapshot.model
        provider = snapshot.provider
    }
}
