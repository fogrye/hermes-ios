import Foundation

// Which models the picker shows, which are starred, which were typed in by hand: a port of Hermes Desktop's
// `store/model-visibility.ts`, `store/favorite-models.ts` and `store/custom-models.ts`. Pure logic over a value type;
// the app persists `ModelPreferences` per server.

/// A model the user typed in rather than picked from a provider's catalog.
public struct CustomModel: Hashable, Sendable, Codable {
    public var provider: String
    public var model: String

    public init(provider: String, model: String) {
        self.provider = provider
        self.model = model
    }
}

/// A model and its optional `…-fast` sibling, collapsed into one logical row. `id` is the canonical (base) model.
public struct ModelFamily: Hashable, Sendable {
    public var id: String
    public var fastID: String?

    public init(id: String, fastID: String?) {
        self.id = id
        self.fastID = fastID
    }
}

/// The key functions and the stateless resolution rules.
public enum ModelVisibility {
    /// Models shown per provider before the user has customized the list.
    public static let defaultVisiblePerProvider = 50

    /// Stable key for a provider/model pair (`::` avoids colliding with ids that contain a single colon).
    public static func key(_ provider: String, _ model: String) -> String { "\(provider)::\(model)" }

    /// The key stored when the user hides ALL models of a provider (distinguishes "hid everything" from "never customized").
    public static func sentinelKey(_ provider: String) -> String { key(provider, "") }

    public static func isSentinel(_ key: String) -> Bool { key.hasSuffix("::") }

    /// A base model and its `…-fast` variant become one family; a date-pinned snapshot folds into its rolling alias.
    /// Order follows the base model's position; a `…-fast` model without a base stands alone.
    public static func collapseFamilies(_ models: [String]) -> [ModelFamily] {
        let present = Set(models)
        var families: [ModelFamily] = []
        var consumed = Set<String>()
        for model in models where !consumed.contains(model) {
            if model.lowercased().hasSuffix("-fast"), present.contains(String(model.dropLast(5))) { continue }
            if let alias = datePinnedBase(model), present.contains(alias) { continue }
            let fast = "\(model)-fast"
            let hasFast = present.contains(fast)
            families.append(ModelFamily(id: model, fastID: hasFast ? fast : nil))
            consumed.insert(model)
            if hasFast { consumed.insert(fast) }
        }
        return families
    }

    /// `claude-opus-4-5-20251101` → `claude-opus-4-5`; `nil` when the id has no trailing 8-digit date.
    private static func datePinnedBase(_ model: String) -> String? {
        guard let range = model.range(of: #"-\d{8}$"#, options: .regularExpression) else { return nil }
        return String(model[..<range.lowerBound])
    }

    /// The curated default keys of one provider: its featured shortlist when it publishes one, else the top N families.
    static func defaults(of provider: ModelProviderOption, admit: (String) -> Bool = { _ in true }) -> Set<String> {
        let families = collapseFamilies(provider.models)
        let chosen = provider.featuredModels.isEmpty
            ? Array(families.prefix(defaultVisiblePerProvider))
            : families.filter { provider.featuredModels.contains($0.id) }
        return Set(chosen.map { key(provider.slug, $0.id) }.filter(admit))
    }

    /// The default-visible key set: the curated top-N per provider.
    public static func defaultVisibleKeys(_ providers: [ModelProviderOption]) -> Set<String> {
        providers.reduce(into: Set<String>()) { $0.formUnion(defaults(of: $1)) }
    }

    /// The canonical working set: the stored keys plus the curated defaults for any provider the user has not customized.
    /// Hide-all sentinels are kept (this is the set toggles mutate and persist). A curated provider still admits models
    /// absent from `known` (they arrived after the last curation); a provider hidden outright stays hidden.
    /// With no snapshot (`known == nil`) nothing counts as new.
    public static func resolveVisibleKeys(
        stored: Set<String>?, providers: [ModelProviderOption], known: Set<String>?
    ) -> Set<String> {
        guard let stored else { return defaultVisibleKeys(providers) }
        if stored.isEmpty { return [] }
        var next = stored
        for provider in providers {
            if stored.contains(sentinelKey(provider.slug)) { continue }
            let prefix = "\(provider.slug)::"
            let hasStoredProvider = stored.contains { $0.hasPrefix(prefix) && !isSentinel($0) }
            if !hasStoredProvider {
                next.formUnion(defaults(of: provider))
            } else if let known {
                next.formUnion(defaults(of: provider, admit: { !known.contains($0) }))
            }
        }
        return next
    }

    /// `resolveVisibleKeys` with the bookkeeping sentinels stripped: what is shown.
    public static func effectiveVisibleKeys(
        stored: Set<String>?, providers: [ModelProviderOption], known: Set<String>?
    ) -> Set<String> {
        resolveVisibleKeys(stored: stored, providers: providers, known: known).filter { !isSentinel($0) }
    }

    /// The next persisted set when one model row is toggled. Seeds from the resolved set so other providers' hide-all
    /// sentinels survive. Toggling off a provider's last model records its sentinel; re-enabling clears only that sentinel.
    public static func toggled(
        stored: Set<String>?, providers: [ModelProviderOption], provider slug: String, model: String, known: Set<String>?
    ) -> Set<String> {
        var next = resolveVisibleKeys(stored: stored, providers: providers, known: known)
        let modelKey = key(slug, model)
        let sentinel = sentinelKey(slug)
        if next.contains(modelKey) {
            next.remove(modelKey)
            let remaining = next.contains { $0.hasPrefix("\(slug)::") && !isSentinel($0) }
            if !remaining { next.insert(sentinel) }
        } else {
            next.remove(sentinel)
            next.insert(modelKey)
        }
        return next
    }

    /// The next persisted set when a provider's master switch flips: on enables every family (and clears the sentinel),
    /// off removes them all and records the sentinel.
    public static func providerSet(
        stored: Set<String>?, providers: [ModelProviderOption], provider slug: String, visible: Bool, known: Set<String>?
    ) -> Set<String> {
        var next = resolveVisibleKeys(stored: stored, providers: providers, known: known)
        let sentinel = sentinelKey(slug)
        let families = collapseFamilies(providers.first { $0.slug == slug }?.models ?? [])
        next = next.filter { !$0.hasPrefix("\(slug)::") }
        if visible {
            for family in families { next.insert(key(slug, family.id)) }
            if families.isEmpty { next.remove(sentinel) }
        } else {
            next.insert(sentinel)
        }
        return next
    }

    // MARK: Custom models

    /// A typed model id: non-empty with no whitespace inside. Nothing stricter; the gateway's switch result decides validity.
    public static func customSlug(_ text: String) -> String? {
        let slug = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return slug.isEmpty || slug.contains(where: \.isWhitespace) ? nil : slug
    }

    /// The slug a search query would add, or `nil` when some provider already lists it exactly.
    public static func customCandidate(search: String, providers: [ModelProviderOption]) -> String? {
        guard let slug = customSlug(search) else { return nil }
        let wanted = slug.lowercased()
        let listed = providers.contains { $0.models.contains { $0.lowercased() == wanted } }
        return listed ? nil : slug
    }

    /// Catalog rows with the custom models appended to their providers.
    public static func withCustomModels(_ providers: [ModelProviderOption], customs: [CustomModel]) -> [ModelProviderOption] {
        guard !customs.isEmpty else { return providers }
        return providers.map { provider in
            let extra = customs.filter { $0.provider == provider.slug && !provider.models.contains($0.model) }.map(\.model)
            guard !extra.isEmpty else { return provider }
            var copy = provider
            copy.models += extra
            copy.totalModels = max(copy.totalModels, copy.models.count)
            return copy
        }
    }
}

/// What the user chose about the model list, persisted per server: the visible set, the snapshot of models already
/// judged, custom ids and starred models.
public struct ModelPreferences: Hashable, Sendable, Codable {
    /// Explicit visible `provider::model` keys, or `nil` while the curated default applies.
    public var visible: Set<String>?
    /// Every key the user has had a chance to judge; a model absent from it appeared after the last curation.
    public var known: Set<String>?
    public var customs: [CustomModel] = []
    /// Starred `provider::model` keys, in the order they were starred.
    public var favorites: [String] = []

    public init(
        visible: Set<String>? = nil, known: Set<String>? = nil, customs: [CustomModel] = [], favorites: [String] = []
    ) {
        self.visible = visible
        self.known = known
        self.customs = customs
        self.favorites = favorites
    }

    // MARK: Reading

    /// The catalog with the custom models in it: what every list works on.
    public func catalog(_ providers: [ModelProviderOption]) -> [ModelProviderOption] {
        ModelVisibility.withCustomModels(providers, customs: customs)
    }

    /// The keys currently shown (sentinels stripped).
    public func visibleKeys(_ providers: [ModelProviderOption]) -> Set<String> {
        ModelVisibility.effectiveVisibleKeys(stored: visible, providers: catalog(providers), known: known)
    }

    public func isVisible(provider: String, model: String, in providers: [ModelProviderOption]) -> Bool {
        visibleKeys(providers).contains(ModelVisibility.key(provider, model))
    }

    public func isFavorite(provider: String, model: String) -> Bool {
        favorites.contains(ModelVisibility.key(provider, model))
    }

    public func isCustom(provider: String, model: String) -> Bool {
        customs.contains(CustomModel(provider: provider, model: model))
    }

    // MARK: Writing

    /// Persists the visible set and marks every family of `providers` as judged.
    public mutating func setVisible(_ keys: Set<String>, providers: [ModelProviderOption] = []) {
        visible = keys
        guard !providers.isEmpty else { return }
        known = (known ?? []).union(allFamilyKeys(providers))
    }

    public mutating func toggleVisibility(provider: String, model: String, in providers: [ModelProviderOption]) {
        let all = catalog(providers)
        setVisible(
            ModelVisibility.toggled(stored: visible, providers: all, provider: provider, model: model, known: known),
            providers: all
        )
    }

    public mutating func setProviderVisible(_ isVisible: Bool, provider: String, in providers: [ModelProviderOption]) {
        let all = catalog(providers)
        setVisible(
            ModelVisibility.providerSet(stored: visible, providers: all, provider: provider, visible: isVisible, known: known),
            providers: all
        )
    }

    /// One-time adoption of a visible set persisted before the known snapshot existed: the curated defaults the old set
    /// does not contain stay unknown (so the default rule re-admits them); everything else counts as judged.
    public mutating func seedKnown(_ providers: [ModelProviderOption]) {
        guard known == nil, let stored = visible, !providers.isEmpty else { return }
        var seeded = allFamilyKeys(providers)
        for provider in providers where !stored.contains(ModelVisibility.sentinelKey(provider.slug)) {
            for key in ModelVisibility.defaults(of: provider) where !stored.contains(key) { seeded.remove(key) }
        }
        known = seeded
    }

    /// Back to "never customized".
    public mutating func resetVisibility() {
        visible = nil
        known = nil
    }

    /// Edit Models' "Reset to defaults": a custom id sits after the catalog, so where the bare default rule would bring it
    /// back hidden, its provider is curated again with the id shown. Other providers track the live defaults.
    public mutating func resetVisibilityKeepingCustoms(_ providers: [ModelProviderOption]) {
        resetVisibility()
        let all = catalog(providers)
        let defaults = ModelVisibility.defaultVisibleKeys(all)
        for custom in customs {
            guard let row = providers.first(where: { $0.slug == custom.provider }),
                  !defaults.contains(ModelVisibility.key(custom.provider, custom.model)) else { continue }
            showCustom(custom.model, provider: row)
        }
    }

    /// Remembers `model` under `provider` and makes sure it shows (re-resolving that provider first so a provider the user
    /// never curated keeps its default shortlist instead of collapsing to the one new row).
    public mutating func addCustom(provider: String, model: String, row: ModelProviderOption? = nil) {
        guard let slug = ModelVisibility.customSlug(model) else { return }
        if !isCustom(provider: provider, model: slug) { customs.append(CustomModel(provider: provider, model: slug)) }
        if let row { showCustom(slug, provider: row) }
    }

    private mutating func showCustom(_ slug: String, provider row: ModelProviderOption) {
        let merged = ModelVisibility.withCustomModels([row], customs: customs)
        var next = ModelVisibility.resolveVisibleKeys(stored: visible, providers: merged, known: known)
        next.remove(ModelVisibility.sentinelKey(row.slug))
        next.insert(ModelVisibility.key(row.slug, slug))
        setVisible(next, providers: merged)
    }

    public mutating func removeCustom(provider: String, model: String) {
        customs.removeAll { $0.provider == provider && $0.model == model }
    }

    /// Stars or unstars a model (appended to the order).
    public mutating func toggleFavorite(provider: String, model: String) {
        let key = ModelVisibility.key(provider, model)
        if let index = favorites.firstIndex(of: key) { favorites.remove(at: index) } else { favorites.append(key) }
    }

    private func allFamilyKeys(_ providers: [ModelProviderOption]) -> Set<String> {
        providers.reduce(into: Set<String>()) { keys, provider in
            for family in ModelVisibility.collapseFamilies(provider.models) {
                keys.insert(ModelVisibility.key(provider.slug, family.id))
            }
        }
    }
}
