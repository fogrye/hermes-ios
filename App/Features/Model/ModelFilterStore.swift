import Foundation
import HermesCore
import Observation

/// The user's model list preferences for one server (visible models, favorites, custom ids), kept on the device like
/// Hermes Desktop keeps them in localStorage. Shared by every picker of the account.
@MainActor
@Observable
final class ModelFilterStore {
    private(set) var preferences: ModelPreferences

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storageKey: String

    /// `server` keys the stored value: each gateway has its own list.
    init(server: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        storageKey = "hermes.model-preferences.\(server)"
        preferences = defaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(ModelPreferences.self, from: $0) } ?? ModelPreferences()
    }

    /// A store that persists nowhere shared (previews, tests, screens built without an account).
    static func ephemeral() -> ModelFilterStore {
        ModelFilterStore(server: UUID().uuidString, defaults: UserDefaults(suiteName: "hermes.model-filter.\(UUID().uuidString)") ?? .standard)
    }

    // MARK: Intents (each persists)

    func toggleVisibility(provider: String, model: String, in options: ModelOptions) {
        mutate { $0.toggleVisibility(provider: provider, model: model, in: options.authenticatedProviders) }
    }

    func setProviderVisible(_ visible: Bool, provider: String, in options: ModelOptions) {
        mutate { $0.setProviderVisible(visible, provider: provider, in: options.authenticatedProviders) }
    }

    func toggleFavorite(provider: String, model: String) {
        mutate { $0.toggleFavorite(provider: provider, model: model) }
    }

    /// Remembers a typed model id under `provider` and shows it.
    func addCustom(provider: String, model: String, in options: ModelOptions) {
        let row = options.providers.first { $0.slug == provider }
        mutate { $0.addCustom(provider: provider, model: model, row: row) }
    }

    func removeCustom(provider: String, model: String) {
        mutate { $0.removeCustom(provider: provider, model: model) }
    }

    /// "Reset to Defaults": the curated lists again, favorites and custom ids kept.
    func resetVisibility(in options: ModelOptions) {
        mutate { $0.resetVisibilityKeepingCustoms(options.authenticatedProviders) }
    }

    /// Adopts a list saved before the "judged models" snapshot existed; call when the catalog has loaded.
    func seedKnown(from options: ModelOptions) {
        guard preferences.known == nil, preferences.visible != nil else { return }
        mutate { $0.seedKnown(options.authenticatedProviders) }
    }

    private func mutate(_ body: (inout ModelPreferences) -> Void) {
        var next = preferences
        body(&next)
        guard next != preferences else { return }
        preferences = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: storageKey) }
    }
}
