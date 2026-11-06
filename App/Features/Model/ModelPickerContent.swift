import Foundation
import HermesCore

/// The model a picker marks as current: a (provider, model) pair whose provider may be unknown (`provider: "auto"` on a
/// profile default).
nonisolated struct CurrentModel: Equatable {
    var provider: String?
    var model: String?

    init(provider: String? = nil, model: String? = nil) {
        self.provider = provider
        self.model = model
    }
}

nonisolated struct ModelPickerRow: Identifiable, Equatable {
    var providerSlug: String
    var model: String
    /// Desktop's friendly name ("Opus 4.5"); the raw id stays visible beside it.
    var title: String
    var capabilities: ModelCapabilities
    var isCurrent: Bool
    var isFavorite = false
    /// The provider's name while another model the picker lists shares this row's display name ("Sonnet 4.6" of
    /// OpenRouter and of Anthropic); `nil` when the name is unique.
    var qualifier: String?
    /// Which section shows the row (a starred model appears once, under Favorites).
    var sectionID = ""

    var id: String { "\(sectionID)/\(providerSlug)/\(model)" }
    var selection: ModelSelection { ModelSelection(provider: providerSlug, model: model) }
    /// The title with its provider when the name alone would not tell two models apart.
    var displayTitle: String { ModelPickerContent.qualified(title, by: qualifier) }
}

nonisolated struct ModelPickerSection: Identifiable, Equatable {
    static let favoritesID = "favorites"

    var slug: String
    var title: String
    var rows: [ModelPickerRow]

    var id: String { slug }
}

/// A model of the Edit Models list: one row per family (a `…-fast` sibling rides on its base).
nonisolated struct ModelManageRow: Identifiable, Equatable {
    var providerSlug: String
    var model: String
    var title: String
    var isVisible: Bool
    var isFavorite: Bool
    var isCustom: Bool

    var id: String { ModelVisibility.key(providerSlug, model) }
}

nonisolated struct ModelManageSection: Identifiable, Equatable {
    var slug: String
    var title: String
    var rows: [ModelManageRow]
    /// Models of the whole provider (a search narrows `rows`, not these).
    var totalCount: Int
    var shownCount: Int

    var id: String { slug }
    /// The provider switch: on while any of its models shows (partially on when only some do).
    var isOn: Bool { shownCount > 0 }
    var isPartial: Bool { shownCount > 0 && shownCount < totalCount }
    /// "3 of 14 shown"
    var summary: String { "\(shownCount) of \(totalCount) shown" }
}

/// What the picker lists: Favorites first, then the authenticated providers' visible models, filtered by the search text,
/// the current model always shown and marked. A model is the pair (provider, id): only the row of the provider that serves
/// the current model is checked, and a title two providers share carries its provider's name.
nonisolated enum ModelPickerContent {
    static func sections(
        options: ModelOptions, current: CurrentModel, query: String, preferences: ModelPreferences = ModelPreferences()
    ) -> [ModelPickerSection] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let providers = preferences.catalog(options.authenticatedProviders)
        let shown = entries(providers, current: resolve(current, in: options, preferences: preferences), preferences: preferences)

        var rowsByProvider: [(provider: ModelProviderOption, rows: [ModelPickerRow])] = []
        for provider in providers {
            let providerText = "\(provider.slug) \(provider.name)".lowercased()
            let rows = shown.filter { $0.provider.slug == provider.slug }.compactMap { entry -> ModelPickerRow? in
                let haystack = "\(entry.model) \(entry.title) \(providerText)".lowercased()
                guard tokens.allSatisfy(haystack.contains) else { return nil }
                let rivals = shown.filter { $0.title == entry.title && $0.provider.slug != provider.slug }.map(\.provider)
                return ModelPickerRow(
                    providerSlug: provider.slug, model: entry.model, title: entry.title,
                    capabilities: provider.capabilities(of: entry.model), isCurrent: entry.isCurrent, isFavorite: entry.isFavorite,
                    qualifier: rivals.isEmpty ? nil : name(of: provider, among: rivals)
                )
            }
            rowsByProvider.append((provider, rows))
        }

        var sections: [ModelPickerSection] = []
        // Starred models lead, in the order they were starred; each appears once.
        let starred = preferences.favorites.compactMap { favorite in
            rowsByProvider.lazy.flatMap(\.rows).first { ModelVisibility.key($0.providerSlug, $0.model) == favorite }
        }
        if !starred.isEmpty {
            let rows = starred.map { row -> ModelPickerRow in
                var copy = row
                copy.sectionID = ModelPickerSection.favoritesID
                return copy
            }
            sections.append(ModelPickerSection(slug: ModelPickerSection.favoritesID, title: "Favorites", rows: rows))
        }
        let starredIDs = Set(starred.map { ModelVisibility.key($0.providerSlug, $0.model) })
        for (provider, rows) in rowsByProvider {
            let rest = rows.filter { !starredIDs.contains(ModelVisibility.key($0.providerSlug, $0.model)) }.map { row -> ModelPickerRow in
                var copy = row
                copy.sectionID = provider.slug
                return copy
            }
            if !rest.isEmpty { sections.append(ModelPickerSection(slug: provider.slug, title: provider.name, rows: rest)) }
        }
        // The provider serving the current model leads the provider sections (Favorites stay first).
        let firstProvider = sections.firstIndex { $0.slug != ModelPickerSection.favoritesID } ?? 0
        if let lead = sections.firstIndex(where: { $0.slug != ModelPickerSection.favoritesID && $0.rows.contains(where: \.isCurrent) }),
           lead > firstProvider {
            sections.insert(sections.remove(at: lead), at: firstProvider)
        }
        return sections
    }

    /// The Edit Models list: every family of every authenticated provider (custom ids included), filtered by the search.
    static func manageSections(
        options: ModelOptions, preferences: ModelPreferences, query: String
    ) -> [ModelManageSection] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let providers = preferences.catalog(options.authenticatedProviders)
        let visibleKeys = preferences.visibleKeys(providers)
        return providers.compactMap { provider in
            let providerText = "\(provider.slug) \(provider.name)".lowercased()
            let rows: [ModelManageRow] = ModelVisibility.collapseFamilies(provider.models).compactMap { family in
                let title = ModelDisplayName.displayName(family.id)
                let haystack = "\(family.id) \(title) \(providerText)".lowercased()
                guard tokens.allSatisfy(haystack.contains) else { return nil }
                return ModelManageRow(
                    providerSlug: provider.slug, model: family.id, title: title,
                    isVisible: visibleKeys.contains(ModelVisibility.key(provider.slug, family.id)),
                    isFavorite: preferences.isFavorite(provider: provider.slug, model: family.id),
                    isCustom: preferences.isCustom(provider: provider.slug, model: family.id)
                )
            }
            let families = ModelVisibility.collapseFamilies(provider.models)
            let shown = families.filter { visibleKeys.contains(ModelVisibility.key(provider.slug, $0.id)) }.count
            return rows.isEmpty ? nil : ModelManageSection(
                slug: provider.slug, title: provider.name, rows: rows, totalCount: families.count, shownCount: shown
            )
        }
    }

    /// Capabilities of the model the pair names. Never borrowed from another provider: the pair resolves
    /// (`ModelIdentity.resolve`) or the catalog says nothing.
    static func capabilities(in options: ModelOptions, provider: String?, model: String) -> ModelCapabilities? {
        guard let selection = resolve(CurrentModel(provider: provider, model: model), in: options),
              let row = options.providers.first(where: { $0.slug == selection.provider }) else { return nil }
        return row.capabilities[selection.model]
    }

    /// The catalog's (provider, id) for the current model. Unauthenticated providers only count when the provider is named:
    /// their lists are not offered, so they cannot make an unnamed model ambiguous.
    static func resolve(
        _ current: CurrentModel, in options: ModelOptions, preferences: ModelPreferences = ModelPreferences()
    ) -> ModelSelection? {
        guard let model = current.model else { return nil }
        let named = ModelIdentity.specificProvider(current.provider) != nil
        return ModelIdentity.resolve(
            provider: current.provider, model: model,
            in: preferences.catalog(named ? options.providers : options.authenticatedProviders)
        )
    }

    /// "Sonnet 4.6 · OpenRouter": a title with the provider's name (`nil` leaves the title alone).
    static func qualified(_ title: String, by qualifier: String?) -> String {
        qualifier.map { "\(title) · \($0)" } ?? title
    }

    /// The provider to name beside the current model's title, when another model the picker lists under a different
    /// provider has the same display name; `nil` when the name is unique or the provider is not known.
    static func qualifier(for current: CurrentModel, in options: ModelOptions, preferences: ModelPreferences) -> String? {
        guard let model = current.model, !model.isEmpty else { return nil }
        let providers = preferences.catalog(options.authenticatedProviders)
        let resolved = resolve(current, in: options, preferences: preferences)
        guard let own = providers.first(where: { $0.slug == resolved?.provider })
            ?? ModelIdentity.provider(matching: current.provider, in: options.providers) else { return nil }
        let title = ModelDisplayName.displayName(model)
        let rivals = entries(providers, current: resolved, preferences: preferences)
            .filter { $0.title == title && $0.provider.slug != own.slug }.map(\.provider)
        return rivals.isEmpty ? nil : name(of: own, among: rivals)
    }

    // MARK: Shown models

    /// A model the picker lists: visible, starred, or the current one.
    private struct Entry {
        var provider: ModelProviderOption
        var model: String
        var title: String
        var isCurrent: Bool
        var isFavorite: Bool
    }

    private static func entries(
        _ providers: [ModelProviderOption], current: ModelSelection?, preferences: ModelPreferences
    ) -> [Entry] {
        let visibleKeys = preferences.visibleKeys(providers)
        return providers.flatMap { provider -> [Entry] in
            let families = ModelVisibility.collapseFamilies(provider.models)
            let familyIDs = Set(families.map(\.id))
            return provider.models.compactMap { model in
                let isCurrent = current == ModelSelection(provider: provider.slug, model: model)
                // A `-fast` sibling follows its base's visibility; a snapshot folded into its alias shows only when current.
                let baseID = familyIDs.contains(model) ? model : (families.first { $0.fastID == model }?.id)
                let isShown = baseID.map { visibleKeys.contains(ModelVisibility.key(provider.slug, $0)) } ?? false
                let isFavorite = preferences.isFavorite(provider: provider.slug, model: model)
                guard isShown || isCurrent || isFavorite else { return nil }
                return Entry(
                    provider: provider, model: model, title: ModelDisplayName.displayName(model),
                    isCurrent: isCurrent, isFavorite: isFavorite
                )
            }
        }
    }

    /// The provider's display name; its slug when another provider offering the same title carries the same name.
    private static func name(of provider: ModelProviderOption, among rivals: [ModelProviderOption]) -> String {
        rivals.contains { $0.name == provider.name } ? provider.slug : provider.name
    }
}
