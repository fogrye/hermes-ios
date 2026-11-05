import Foundation
import HermesCore
import Observation

/// The host's model catalog (`GET /api/model/options`) per profile, shared by every chat and Settings: fetched once,
/// reused for a few minutes, and joined when several screens ask at the same time.
@MainActor
@Observable
final class ModelCatalog {
    private(set) var optionsByProfile: [String: ModelOptions] = [:]
    private(set) var loadingProfiles: Set<String> = []
    private(set) var failedProfiles: Set<String> = []

    @ObservationIgnored private let dashboard: any DashboardServicing
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let staleAfter: TimeInterval
    @ObservationIgnored private var loadedAt: [String: Date] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    init(dashboard: any DashboardServicing, now: @escaping () -> Date = Date.init, staleAfter: TimeInterval = 300) {
        self.dashboard = dashboard
        self.now = now
        self.staleAfter = staleAfter
    }

    private static func key(_ profile: String?) -> String { ProfileScope.normalized(profile) ?? "" }

    func options(for profile: String?) -> ModelOptions? { optionsByProfile[Self.key(profile)] }
    func isLoading(_ profile: String?) -> Bool { loadingProfiles.contains(Self.key(profile)) }
    func hasFailed(_ profile: String?) -> Bool { failedProfiles.contains(Self.key(profile)) }

    /// Fetches the catalog unless a copy younger than `staleAfter` exists (`force` always asks, even when a fetch that
    /// began before the caller's change is in flight). A fetch already in flight is joined. A failure keeps the
    /// previous copy, if any, and is reported by `hasFailed`.
    func load(profile: String?, force: Bool = false) async {
        let key = Self.key(profile)
        if let task = tasks[key] {
            await task.value
            // The joined fetch may predate the caller's change: ask again, unless another caller already did.
            guard force, tasks[key] == nil else { return }
        }
        if !force, optionsByProfile[key] != nil, let at = loadedAt[key], now().timeIntervalSince(at) < staleAfter { return }
        let task = Task {
            await self.fetch(key: key)
            self.tasks[key] = nil  // before the joiners resume, so a forced reload sees no fetch in flight
        }
        tasks[key] = task
        await task.value
    }

    /// The agent is gone: its catalog is not kept.
    func forget(profile: String) {
        let key = Self.key(profile)
        optionsByProfile[key] = nil
        loadedAt[key] = nil
        failedProfiles.remove(key)
    }

    private func fetch(key: String) async {
        loadingProfiles.insert(key)
        defer { loadingProfiles.remove(key) }
        do {
            optionsByProfile[key] = try await dashboard.modelOptions(profile: key.isEmpty ? nil : key)
            loadedAt[key] = now()
            failedProfiles.remove(key)
        } catch is CancellationError {
            return
        } catch {
            failedProfiles.insert(key)
        }
    }
}
