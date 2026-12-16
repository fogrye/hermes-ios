import Foundation
import HermesCore
import Observation

/// Server and account facts for the Settings form, the Edit Models entry and the sign-out flow. Preferences are bound
/// directly from `preferences` by the view. Agents (including their models) are configured on their own pages.
@MainActor
@Observable
final class SettingsViewModel {
    let account: Account
    let preferences: Preferences

    private(set) var status: ServerStatus?
    private(set) var identity: UserIdentity?
    private(set) var modelInfo: ModelInfo?
    private(set) var isLoading = false
    /// The model catalog behind Edit Models (the default agent's).
    let catalog: ModelCatalog
    /// Which models the pickers list (visibility, favorites), kept on this device.
    let filter: ModelFilterStore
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
    @ObservationIgnored private let storage: CacheStorage?
    /// What the stored chats take on disk; `nil` until it is read (the row shows a placeholder of the same size).
    private(set) var storedBytes: Int?
    /// The MetricKit reports kept on this device; `nil` where the screen has none to offer.
    let diagnostics: DiagnosticsStore?
    /// How many reports are stored; `nil` until counted (the row shows a placeholder of the same size).
    private(set) var diagnosticsCount: Int?

    init(
        account: Account,
        dashboard: any DashboardServicing,
        preferences: Preferences,
        catalog: ModelCatalog,
        filter: ModelFilterStore,
        storage: CacheStorage? = nil,
        diagnostics: DiagnosticsStore? = nil,
        now: @escaping () -> Date = Date.init,
        staleAfter: TimeInterval = 30,
        signOut: @escaping () async -> Void
    ) {
        self.account = account
        self.dashboard = dashboard
        self.preferences = preferences
        self.catalog = catalog
        self.filter = filter
        self.storage = storage
        self.diagnostics = diagnostics
        self.now = now
        self.staleAfter = staleAfter
        signOutAction = signOut
    }

    // MARK: Storage

    /// Whether this device keeps a copy of chats to show (the row exists only then).
    var hasStorage: Bool { storage != nil }

    /// Reads how much the stored chats take (off the main actor).
    func refreshStorage() async {
        guard let storage else { return }
        storedBytes = await storage.size()
    }

    /// The reader clears the stored chats; the figure is read once the files are gone.
    func clearStorage() async {
        guard let storage else { return }
        await storage.clear()
        await refreshStorage()
    }

    // MARK: Diagnostics

    /// Counts the stored reports (off the main actor).
    func refreshDiagnostics() async {
        guard let diagnostics else { return }
        diagnosticsCount = await diagnostics.count()
    }

    /// The reader deletes every stored report.
    func deleteDiagnostics() async {
        guard let diagnostics else { return }
        await diagnostics.removeAll()
        await refreshDiagnostics()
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

    /// The default agent's model as the host reports it: what a chat shows until its own model is known.
    var modelName: String? { modelInfo?.model.flatMap { $0.isEmpty ? nil : $0 } }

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

    func confirmSignOut() async {
        guard !isSigningOut else { return }
        isConfirmingSignOut = false
        isSigningOut = true
        await signOutAction()
        isSigningOut = false
    }
}

/// What Settings can do about the chats this device keeps to show at once (their transcripts and the places the reader left
/// them at): how much they take on disk, and clearing them.
struct CacheStorage {
    var size: @MainActor () async -> Int
    var clear: @MainActor () async -> Void
}
