import Foundation

/// A model is the pair (provider slug, model id). OpenRouter's `anthropic/claude-sonnet-4.6` and Anthropic's
/// `claude-sonnet-4-6` are two models that read alike ("Sonnet 4.6"), so nothing here ever pairs a model with a provider by
/// its display name, or by an id normalised past its vendor prefix, unless exactly one provider can claim it.
public enum ModelIdentity {
    /// The provider a server field names: `nil` for a missing, empty or `auto` ("resolve it for me") value, which proves
    /// nothing about the provider and so never replaces one that is known.
    public static func specificProvider(_ raw: String?) -> String? {
        guard let slug = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !slug.isEmpty,
              slug.caseInsensitiveCompare("auto") != .orderedSame else { return nil }
        return slug
    }

    /// The same id spelled as the servers mix it: case and dots for dashes (`claude-sonnet-4.6` is `claude-sonnet-4-6`).
    /// The vendor prefix stays: `anthropic/claude-sonnet-4.6` is another model than `claude-sonnet-4-6`.
    public static func sameModel(_ lhs: String, _ rhs: String) -> Bool {
        spelling(lhs) == spelling(rhs)
    }

    /// The row that `provider` names, by slug first and then by the other spellings a session reports for it.
    public static func provider(matching provider: String?, in providers: [ModelProviderOption]) -> ModelProviderOption? {
        guard let wanted = specificProvider(provider)?.lowercased() else { return nil }
        return providers.first { $0.slug.lowercased() == wanted }
            ?? providers.first { $0.aliases.contains { $0.lowercased() == wanted } }
    }

    /// The (provider slug, listed model id) a pair names in the catalog, or `nil` when the catalog cannot say.
    ///
    /// With a provider: that provider's row and the id it lists for `model` (see `listedID`). Without one (missing, empty,
    /// `auto`): the one provider that lists the model under any spelling or vendor prefix. A second candidate is no answer:
    /// an exact id of one provider does not prove the session is not on the other that lists the same model.
    public static func resolve(provider: String?, model: String, in providers: [ModelProviderOption]) -> ModelSelection? {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return nil }
        if specificProvider(provider) != nil {
            guard let row = Self.provider(matching: provider, in: providers), let id = listedID(for: model, in: row) else { return nil }
            return ModelSelection(provider: row.slug, model: id)
        }
        let candidates = providers.compactMap { row in listedID(for: model, in: row).map { ModelSelection(provider: row.slug, model: $0) } }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// The id `row` lists for `model` as a session may spell it: the same string, else the same spelling (dots for dashes,
    /// case), else the same model without its vendor prefix, in that order of preference.
    public static func listedID(for model: String, in row: ModelProviderOption) -> String? {
        if row.models.contains(model) { return model }
        if let same = row.models.first(where: { sameModel($0, model) }) { return same }
        let bare = row.models.filter { stripped($0) == stripped(model) }
        return bare.count == 1 ? bare[0] : nil
    }

    private static func spelling(_ model: String) -> String {
        model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: ".", with: "-")
    }

    private static func stripped(_ model: String) -> String {
        spelling(ModelDisplayName.baseID(model))
    }
}
