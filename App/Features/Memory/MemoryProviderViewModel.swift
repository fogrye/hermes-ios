import Foundation
import HermesCore
import Observation

/// One memory provider's page: what it is, whether it can load, its settings form, and "Use" / "Save and Use".
///
/// The server's form (`GET /api/memory/providers/{name}/config`) lists the provider's settings with their kinds; secrets
/// are write-only (the server says whether one is stored, never what it is). Saving stores the values and then selects the
/// provider, which the server only does once it is ready.
@MainActor
@Observable
final class MemoryProviderViewModel {
    private(set) var provider: MemoryProviderStatus
    private(set) var isActive: Bool
    private(set) var config: MemoryProviderConfig?
    private(set) var loadState: LoadState = .idle
    /// The form's values by field key (secrets: only what the user typed).
    var values: [String: String] = [:]
    private(set) var isSaving = false
    var error: String?
    private(set) var notice: String?

    @ObservationIgnored private let profile: String?
    @ObservationIgnored private let memory: any MemoryServicing
    /// Called after the provider's state on the server changed (the Memory screen refreshes its status).
    @ObservationIgnored var onChanged: (() async -> Void)?

    init(provider: MemoryProviderStatus, active: Bool, profile: String?, memory: any MemoryServicing) {
        self.provider = provider
        isActive = active
        self.profile = profile
        self.memory = memory
    }

    var name: String { provider.name }
    var title: String { config?.label ?? provider.name }

    /// The fields to show for what the form holds now.
    var visibleFields: [MemoryProviderField] { config?.visibleFields(values: values) ?? [] }

    /// Whether the provider can be selected without touching its form.
    var canUseAsIs: Bool { provider.readiness == .ready && !isActive }

    /// Whether saving the form can make the provider usable: it loads once its own requirements are met.
    var canSave: Bool {
        guard !isSaving, config != nil else { return false }
        return provider.readiness == .ready || provider.readiness == .needsConfig
    }

    /// Why the provider cannot be used at all (dependencies missing, plugin off), in the user's words; `nil` otherwise.
    var unavailableReason: String? {
        switch provider.readiness {
        case .unavailable:
            if !provider.externalDependencies.isEmpty {
                return "Needs \(provider.externalDependencies.joined(separator: ", ")) on the Hermes host."
            }
            return "Not available on this Hermes host. Check its dependencies and that the plugin is on."
        case .missing:
            return "This provider is configured but not installed on the Hermes host."
        default:
            return nil
        }
    }

    // MARK: Loading

    func load() async {
        if config == nil { loadState = .loading }
        do {
            let loaded = try await memory.memoryProviderConfig(name: provider.name, profile: profile)
            config = loaded
            if values.isEmpty {
                values = Dictionary(uniqueKeysWithValues: loaded.fields.filter { $0.kind != .secret }.map { ($0.key, $0.value) })
            }
            loadState = .loaded
        } catch {
            if config == nil { loadState = .failed(ErrorText.describe(error, subject: "provider")) } else { loadState = .loaded }
        }
    }

    /// Takes the provider's newest status (after the Memory screen refreshed it).
    func update(provider: MemoryProviderStatus, active: Bool) {
        self.provider = provider
        isActive = active
    }

    // MARK: Using

    /// Selects the provider as it is.
    func use() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            try await memory.selectMemoryProvider(provider.name, profile: profile)
            isActive = true
            notice = "Using \(provider.name)."
            await onChanged?()
            return true
        } catch {
            self.error = ErrorText.describe(error, subject: "provider")
            return false
        }
    }

    /// Switches back to built-in memory only.
    func deactivate() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            try await memory.selectMemoryProvider("", profile: profile)
            isActive = false
            notice = "Using built-in memory only."
            await onChanged?()
            return true
        } catch {
            self.error = ErrorText.describe(error, subject: "provider")
            return false
        }
    }

    /// Stores the form and selects the provider. The server saves the values first and then refuses a provider that is
    /// still not ready, so a refusal can leave the values stored: the form is read back to show what is set.
    func saveAndUse() async -> Bool {
        guard canSave else { return false }
        isSaving = true
        defer { isSaving = false }
        error = nil
        notice = nil
        do {
            try await memory.saveMemoryProviderConfig(name: provider.name, values: submission(), profile: profile)
            isActive = true
            notice = "Saved. Using \(provider.name)."
            clearSecrets()
            await onChanged?()
            await load()
            return true
        } catch {
            self.error = ErrorText.describe(error, subject: "provider")
            await onChanged?()
            await load()
            return false
        }
    }

    /// The values to send: typed ones per the field's kind; a secret only when the user typed one.
    private func submission() -> [String: JSONValue] {
        var body: [String: JSONValue] = [:]
        for field in visibleFields {
            let text = values[field.key] ?? ""
            switch field.kind {
            case .secret:
                if !text.isEmpty { body[field.key] = .string(text) }
            case .boolean:
                body[field.key] = .bool(text == "true")
            case .integer, .number:
                body[field.key] = Double(text).map(JSONValue.number) ?? .string(text)
            case .text, .select:
                body[field.key] = .string(text)
            }
        }
        return body
    }

    private func clearSecrets() {
        for field in config?.fields ?? [] where field.kind == .secret { values[field.key] = nil }
    }
}
