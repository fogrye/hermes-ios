import Foundation
import HermesCore
import Observation

/// Read-only server/account facts for the Settings form plus the sign-out flow. Preferences are bound directly
/// from `preferences` by the view.
@MainActor
@Observable
final class SettingsViewModel {
    let account: Account
    let preferences: Preferences

    private(set) var status: ServerStatus?
    private(set) var identity: UserIdentity?
    private(set) var modelInfo: ModelInfo?
    private(set) var isLoading = false
    /// The model catalog the default-model picker lists.
    let catalog: ModelCatalog
    /// Which models that picker lists (visibility, favorites), kept on this device.
    let filter: ModelFilterStore
    var isPickingDefaultModel = false
    private(set) var isSavingDefaultModel = false
    /// A guarded default model awaiting the user's agreement (the alert shows its message).
    var defaultModelConfirmation: ModelControls.Confirmation?
    /// One-shot failure text of the last default-model change.
    var defaultModelError: String?
    /// True once the first load finished (answered or not): rows still without a value then show "—", not a placeholder.
    private(set) var hasLoaded = false
    var isConfirmingSignOut = false
    private(set) var isSigningOut = false

    @ObservationIgnored private let dashboard: any DashboardServicing
    @ObservationIgnored private let signOutAction: () async -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let staleAfter: TimeInterval
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var lastLoadedAt: Date?

    init(
        account: Account,
        dashboard: any DashboardServicing,
        preferences: Preferences,
        catalog: ModelCatalog? = nil,
        filter: ModelFilterStore? = nil,
        now: @escaping () -> Date = Date.init,
        staleAfter: TimeInterval = 30,
        signOut: @escaping () async -> Void
    ) {
        self.account = account
        self.dashboard = dashboard
        self.preferences = preferences
        self.catalog = catalog ?? ModelCatalog(dashboard: dashboard)
        self.filter = filter ?? .ephemeral()
        self.now = now
        self.staleAfter = staleAfter
        signOutAction = signOut
    }

    // MARK: Display values

    var accountName: String {
        identity?.displayName.flatMap { $0.isEmpty ? nil : $0 }
            ?? account.displayName
            ?? identity?.userID
            ?? "Signed in"
    }

    /// False until the account's name is known (from the stored account or the server): the form shows a placeholder.
    var isIdentityKnown: Bool { identity != nil || account.displayName != nil }

    var accountDetail: String? {
        identity?.email.flatMap { $0.isEmpty ? nil : $0 } ?? identity?.userID
    }

    var providerName: String? {
        (identity?.provider ?? tokenProvider).flatMap { $0.isEmpty ? nil : $0 }
    }

    var serverURL: String { account.server.description }

    var hermesVersion: String? { status?.version }

    var modelName: String? { modelInfo?.model.flatMap { $0.isEmpty ? nil : $0 } }

    var modelProvider: String? { modelInfo?.provider.flatMap { $0.isEmpty ? nil : $0 } }

    /// The profile default as the picker marks it.
    var defaultModelSelection: CurrentModel { CurrentModel(provider: modelProvider, model: modelName) }

    /// "Opus 4.6" for the default model, `nil` until it is known.
    var defaultModelTitle: String? { modelName.map(ModelDisplayName.displayName) }

    var contextLength: String? {
        modelInfo?.effectiveContextLength.map { "\($0.formatted()) tokens" }
    }

    private var tokenProvider: String? {
        if case let .bearer(tokens) = account.credential { return tokens.provider }
        if case .sessionToken = account.credential { return "Session token" }
        return nil
    }

    // MARK: Intents

    /// Loads status, identity and model info (each request fails independently; whatever answered is shown). A load
    /// already in flight is joined, not repeated, and keeps going when the screen that asked for it disappears.
    func load() async {
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task { await self.fetch() }
        loadTask = task
        await task.value
        loadTask = nil
    }

    /// For the screen's appearance: values already shown stay, and are refreshed silently when older than `staleAfter`.
    func revalidate() async {
        if let lastLoadedAt, now().timeIntervalSince(lastLoadedAt) < staleAfter { return }
        await load()
    }

    private func fetch() async {
        isLoading = true
        defer { isLoading = false }
        async let status = try? dashboard.status()
        async let identity = try? dashboard.me()
        async let model = try? dashboard.modelInfo(profile: nil)
        let (loadedStatus, loadedIdentity, loadedModel) = await (status, identity, model)
        self.status = loadedStatus ?? self.status
        self.identity = loadedIdentity ?? self.identity
        modelInfo = loadedModel ?? modelInfo
        hasLoaded = true
        lastLoadedAt = now()
    }

    func requestSignOut() {
        isConfirmingSignOut = true
    }

    /// Sets the profile default for NEW chats (`POST /api/model/set`, which writes the host's config). A guarded model
    /// asks first: `defaultModelConfirmation` is set and `confirmDefaultModel()` resends it.
    func pickDefaultModel(_ selection: ModelSelection, confirmExpensive: Bool = false) async {
        guard !isSavingDefaultModel else { return }
        isSavingDefaultModel = true
        defer { isSavingDefaultModel = false }
        defaultModelError = nil
        do {
            let result = try await dashboard.setDefaultModel(
                provider: selection.provider, model: selection.model, profile: nil, confirmExpensive: confirmExpensive
            )
            switch result {
            case .applied:
                modelInfo = ModelInfo(model: selection.model, provider: selection.provider, effectiveContextLength: nil)
                async let info = try? dashboard.modelInfo(profile: nil)
                async let options: Void = catalog.load(profile: nil, force: true)
                modelInfo = await info ?? modelInfo
                await options
            case let .confirmationRequired(message):
                if confirmExpensive {
                    defaultModelError = "The server asked for confirmation again. The default model was not changed."
                } else {
                    defaultModelConfirmation = ModelControls.Confirmation(message: message, selection: selection)
                }
            }
        } catch {
            defaultModelError = "Couldn't change the default model. \(ChatErrorText.describe(error))"
        }
    }

    /// The user agreed to the pending `defaultModelConfirmation`.
    func confirmDefaultModel() async {
        guard let pending = defaultModelConfirmation else { return }
        defaultModelConfirmation = nil
        await pickDefaultModel(pending.selection, confirmExpensive: true)
    }

    func confirmSignOut() async {
        guard !isSigningOut else { return }
        isConfirmingSignOut = false
        isSigningOut = true
        await signOutAction()
        isSigningOut = false
    }
}
