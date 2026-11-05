import Foundation
import HermesCore

/// The model a picker marks as current. Either part may be unknown (`provider: "auto"` on a profile default).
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
    /// Which section shows the row (a starred model appears once, under Favorites).
    var sectionID = ""

    var id: String { "\(sectionID)/\(providerSlug)/\(model)" }
    var selection: ModelSelection { ModelSelection(provider: providerSlug, model: model) }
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
/// the current model always shown and marked.
nonisolated enum ModelPickerContent {
    static func sections(
        options: ModelOptions, current: CurrentModel, query: String, preferences: ModelPreferences = ModelPreferences()
    ) -> [ModelPickerSection] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let known = Set(options.providers.map(\.slug))
        let pinnedProvider = current.provider.flatMap { known.contains($0) ? $0 : nil }
        let providers = preferences.catalog(options.authenticatedProviders)
        let visibleKeys = preferences.visibleKeys(providers)
        var marked = false

        var rowsByProvider: [(provider: ModelProviderOption, rows: [ModelPickerRow])] = []
        for provider in providers {
            let providerText = "\(provider.slug) \(provider.name)".lowercased()
            let families = ModelVisibility.collapseFamilies(provider.models)
            let familyIDs = Set(families.map(\.id))
            var rows: [ModelPickerRow] = []
            for model in provider.models {
                let title = ModelDisplayName.displayName(model)
                let providerFits = pinnedProvider.map { $0 == provider.slug } ?? true
                // Without a known provider the same model may appear under several: only the first is marked.
                let isCurrent = current.model.map { matches(model, $0) } == true && providerFits && !marked
                if isCurrent { marked = true }
                // A `-fast` sibling follows its base's visibility; a snapshot folded into its alias shows only when current.
                let baseID = familyIDs.contains(model) ? model : (families.first { $0.fastID == model }?.id)
                let isShown = baseID.map { visibleKeys.contains(ModelVisibility.key(provider.slug, $0)) } ?? false
                let isFavorite = preferences.isFavorite(provider: provider.slug, model: model)
                guard isShown || isCurrent || isFavorite else { continue }
                let haystack = "\(model) \(title) \(providerText)".lowercased()
                guard tokens.allSatisfy(haystack.contains) else { continue }
                rows.append(ModelPickerRow(
                    providerSlug: provider.slug, model: model, title: title,
                    capabilities: provider.capabilities(of: model), isCurrent: isCurrent, isFavorite: isFavorite
                ))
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

    /// Capabilities of `model` from the catalog: under `provider` when it names a catalog provider, else wherever it is listed.
    static func capabilities(in options: ModelOptions, provider: String?, model: String) -> ModelCapabilities? {
        let rows = provider.flatMap { slug in options.providers.first { $0.slug == slug } }.map { [$0] } ?? options.providers
        for row in rows {
            if let exact = row.capabilities[model] { return exact }
            if let key = row.capabilities.keys.first(where: { matches($0, model) }) { return row.capabilities[key] }
        }
        return nil
    }

    /// Same model under the spellings the server mixes: provider prefix, case, `4.6` vs `4-6`.
    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs) == normalized(rhs)
    }

    private static func normalized(_ model: String) -> String {
        ModelDisplayName.baseID(model).lowercased().replacingOccurrences(of: ".", with: "-")
    }
}
