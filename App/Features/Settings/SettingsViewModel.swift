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
    var isConfirmingSignOut = false
    private(set) var isSigningOut = false

    @ObservationIgnored private let dashboard: any DashboardServicing
    @ObservationIgnored private let signOutAction: () async -> Void

    init(account: Account, dashboard: any DashboardServicing, preferences: Preferences, signOut: @escaping () async -> Void) {
        self.account = account
        self.dashboard = dashboard
        self.preferences = preferences
        signOutAction = signOut
    }

    // MARK: Display values

    var accountName: String {
        identity?.displayName.flatMap { $0.isEmpty ? nil : $0 }
            ?? account.displayName
            ?? identity?.userID
            ?? "Signed in"
    }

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

    var contextLength: String? {
        modelInfo?.effectiveContextLength.map { "\($0.formatted()) tokens" }
    }

    private var tokenProvider: String? {
        if case let .bearer(tokens) = account.credential { return tokens.provider }
        if case .sessionToken = account.credential { return "Session token" }
        return nil
    }

    // MARK: Intents

    /// Each request fails independently; whatever answered is shown.
    func load() async {
        isLoading = true
        defer { isLoading = false }
        async let status = try? dashboard.status()
        async let identity = try? dashboard.me()
        async let model = try? dashboard.modelInfo(profile: nil)
        let (loadedStatus, loadedIdentity, loadedModel) = await (status, identity, model)
        self.status = loadedStatus ?? self.status
        self.identity = loadedIdentity ?? self.identity
        modelInfo = loadedModel ?? modelInfo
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
