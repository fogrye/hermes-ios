import Foundation

// Model selection: the catalog (`GET /api/model/options`), the pick the user makes, and the result of switching.

/// What one model can do (`capabilities` of a provider row).
public struct ModelCapabilities: Hashable, Sendable, Decodable {
    public var fast: Bool
    public var reasoning: Bool
    /// `nil` when the server did not say; only an explicit `false` withdraws the "off" level.
    public var canDisableReasoning: Bool?

    public init(fast: Bool = false, reasoning: Bool = false, canDisableReasoning: Bool? = nil) {
        self.fast = fast
        self.reasoning = reasoning
        self.canDisableReasoning = canDisableReasoning
    }

    enum CodingKeys: String, CodingKey {
        case fast
        case reasoning
        case canDisableReasoning = "can_disable_reasoning"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fast = try c.decodeIfPresent(Bool.self, forKey: .fast) ?? false
        reasoning = try c.decodeIfPresent(Bool.self, forKey: .reasoning) ?? false
        canDisableReasoning = try c.decodeIfPresent(Bool.self, forKey: .canDisableReasoning)
    }
}

/// One provider of `GET /api/model/options` with the models it offers.
public struct ModelProviderOption: Hashable, Sendable, Decodable, Identifiable {
    public var slug: String
    public var name: String
    public var models: [String]
    public var totalModels: Int
    public var authenticated: Bool
    public var isCurrent: Bool
    public var capabilities: [String: ModelCapabilities]
    public var featuredModels: [String]
    /// Other spellings a session reports for this provider (`custom:<name>` for a provider the user defined).
    public var aliases: [String]

    public var id: String { slug }

    public init(
        slug: String,
        name: String? = nil,
        models: [String] = [],
        totalModels: Int? = nil,
        authenticated: Bool = true,
        isCurrent: Bool = false,
        capabilities: [String: ModelCapabilities] = [:],
        featuredModels: [String] = [],
        aliases: [String] = []
    ) {
        self.slug = slug
        self.name = name ?? slug
        self.models = models
        self.totalModels = totalModels ?? models.count
        self.authenticated = authenticated
        self.isCurrent = isCurrent
        self.capabilities = capabilities
        self.featuredModels = featuredModels
        self.aliases = aliases
    }

    enum CodingKeys: String, CodingKey {
        case slug, name, models, authenticated, capabilities
        case totalModels = "total_models"
        case isCurrent = "is_current"
        case featuredModels = "featured_models"
        case aliases
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        name = try c.decodeIfPresent(String.self, forKey: .name).flatMap { $0.isEmpty ? nil : $0 } ?? slug
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        totalModels = try c.decodeIfPresent(Int.self, forKey: .totalModels) ?? models.count
        authenticated = try c.decodeIfPresent(Bool.self, forKey: .authenticated) ?? false
        isCurrent = try c.decodeIfPresent(Bool.self, forKey: .isCurrent) ?? false
        capabilities = try c.decodeIfPresent([String: ModelCapabilities].self, forKey: .capabilities) ?? [:]
        featuredModels = try c.decodeIfPresent([String].self, forKey: .featuredModels) ?? []
        aliases = (try? c.decodeIfPresent([String].self, forKey: .aliases)) ?? []
    }

    public func capabilities(of model: String) -> ModelCapabilities {
        capabilities[model] ?? ModelCapabilities()
    }
}

/// `GET /api/model/options`: every provider the host knows plus the profile's current default.
public struct ModelOptions: Hashable, Sendable, Decodable {
    public var providers: [ModelProviderOption]
    /// The profile default (`model` may carry a provider prefix such as `anthropic/claude-opus-4.6`).
    public var model: String?
    public var provider: String?

    public init(providers: [ModelProviderOption], model: String? = nil, provider: String? = nil) {
        self.providers = providers
        self.model = model
        self.provider = provider
    }

    /// Providers the user can actually pick from: Desktop lists only authenticated ones.
    public var authenticatedProviders: [ModelProviderOption] { providers.filter(\.authenticated) }
}

/// A model and the provider that serves it: what a pick names on the wire (`<model> --provider <slug>`).
public struct ModelSelection: Hashable, Sendable {
    public var provider: String
    public var model: String

    public init(provider: String, model: String) {
        self.provider = provider
        self.model = model
    }
}

/// How a model switch ended. A guarded target (cost, data policy, huge context) is refused until the user confirms.
public enum ModelSwitchResult: Hashable, Sendable {
    /// Applied. `deferred`: the session was busy, the pick takes effect when the next turn starts.
    case applied(model: String?, deferred: Bool)
    /// Nothing changed; resend with the confirmation flag after the user agreed to `message`.
    case confirmationRequired(message: String)
}

/// The server refused a revision-fenced session change (`session.mutate`, `error.data.reason`; the answer to a prompt the
/// same way). Nothing was written.
public struct SessionMutationRefusal: Error, Hashable, Sendable {
    public var reason: String
    /// The `session.mutate` operation that was refused (`model`, `rewind`, `compress`, `branch`, `workspace`), or `prompt`
    /// for the answer to an approval or a question.
    public var operation: String
    /// The server's own words for an `invalid_params` refusal (`error.data.detail`).
    public var detail: String?

    public init(reason: String, operation: String = "model", detail: String? = nil) {
        self.reason = reason
        self.operation = operation
        self.detail = detail
    }

    /// What the refusal means for the person using the app. The wire codes are never shown.
    public var userMessage: String {
        // The model switch has its own sentences; every other operation (and an answer to a prompt) shares general ones.
        let isModel = operation == "model"
        func words(model: String, general: String) -> String { isModel ? model : general }
        switch reason {
        case "session_busy":
            return words(
                model: "Hermes is working. Switch the model when the turn ends.",
                general: "Hermes is working. Try again when the turn ends."
            )
        case "revision_conflict", "stale_generation":
            if operation == "prompt" { return "This request is no longer open." }
            return words(
                model: "The chat changed while the model was being switched. Try again.",
                general: "The chat changed on the server. Try again."
            )
        case "model_resolution_failed":
            return "Hermes can't find that model on its provider. It may have been removed; pick another."
        case "permission_denied":
            return words(
                model: "This account isn't allowed to change the model of this chat.",
                general: "This account isn't allowed to change this chat."
            )
        case "not_found": return "Hermes couldn't find this chat on the server. Reopen the chat and try again."
        case "session_deleted": return "This chat was deleted on the server."
        case "runtime_draining": return "Hermes is restarting. Try again in a moment."
        case "unknown_execution":
            return words(
                model: "A turn of this chat was interrupted. Open the chat again, then switch the model.",
                general: "A turn of this chat was interrupted. Open the chat again, then try again."
            )
        case "storage_unavailable": return "Hermes can't save the change right now. Try again in a moment."
        default: return "Hermes didn't accept the change."
        }
    }
}

/// Hermes' reasoning levels in ascending order (`none` is thinking switched off, not a level).
public enum ReasoningEffort: String, CaseIterable, Hashable, Sendable {
    case none, minimal, low, medium, high, xhigh, max, ultra

    /// What the server assumes when nothing was chosen.
    public static let `default`: Self = .medium

    /// The levels the picker offers: the common scale; `ultra` only shows when it is the current value.
    public static let selectable: [Self] = [.minimal, .low, .medium, .high, .xhigh, .max]

    public init?(serverValue: String?) {
        guard let value = serverValue?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        switch value {
        case "false", "disabled": self = .none
        default: self.init(rawValue: value)
        }
    }

    /// Compact label for the pill (Desktop `SHORT_LABELS`).
    public var shortLabel: String {
        switch self {
        case .none: "Off"
        case .minimal: "Min"
        case .low: "Low"
        case .medium: "Med"
        case .high: "High"
        case .xhigh: "XHigh"
        case .max: "Max"
        case .ultra: "Ultra"
        }
    }

    public var title: String {
        switch self {
        case .none: "Off"
        case .minimal: "Minimal"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        case .max: "Max"
        case .ultra: "Ultra"
        }
    }
}

/// What a new chat starts with when the user picked a model, reasoning level or speed (or a working folder) before the
/// first message. `session.create` accepts them as `model`, `provider`, `reasoning_effort`, `fast` and `cwd` (a server with
/// the canonical session authority takes `reasoning` and `service_tier` for the level and speed; the gateway client knows).
public struct SessionOverrides: Hashable, Sendable {
    public var model: ModelSelection?
    public var reasoning: ReasoningEffort?
    /// `nil` inherits the profile; `true` pins fast mode, `false` pins normal speed.
    public var fast: Bool?
    /// The folder the chat runs in, chosen through "Run In" (a project or one of its worktrees). Sent with
    /// `cwd_explicit`, so it wins over the agent's configured working directory. `nil` lets the host decide.
    public var cwd: String?

    public init(model: ModelSelection? = nil, reasoning: ReasoningEffort? = nil, fast: Bool? = nil, cwd: String? = nil) {
        self.model = model
        self.reasoning = reasoning
        self.fast = fast
        self.cwd = cwd
    }

    public static let none = Self()

    public var isEmpty: Bool { model == nil && reasoning == nil && fast == nil && cwd == nil }
}
