import Foundation
import HermesCore
import Observation

/// The user's model list preferences for one server (visible models, favorites, custom ids), kept on the device like
/// Hermes Desktop keeps them in localStorage. Shared by every picker of the account.
@MainActor
@Observable
final class ModelFilterStore {
    private(set) var preferences: ModelPreferences

    @ObservationIgnored private let storage: PerServerDefaults<ModelPreferences>

    /// `server` keys the stored value: each gateway has its own list.
    init(server: String, defaults: UserDefaults) {
        storage = PerServerDefaults(prefix: "hermes.model-preferences.", server: server, defaults: defaults)
        preferences = storage.load() ?? ModelPreferences()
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
        storage.save(next)
    }
}
