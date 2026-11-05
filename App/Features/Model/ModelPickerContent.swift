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

    var id: String { "\(providerSlug)/\(model)" }
    var selection: ModelSelection { ModelSelection(provider: providerSlug, model: model) }
}

nonisolated struct ModelPickerSection: Identifiable, Equatable {
    var slug: String
    var title: String
    var rows: [ModelPickerRow]

    var id: String { slug }
}

/// What the picker lists: authenticated providers as sections, filtered by the search text, the current model marked.
nonisolated enum ModelPickerContent {
    static func sections(options: ModelOptions, current: CurrentModel, query: String) -> [ModelPickerSection] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let known = Set(options.providers.map(\.slug))
        let pinnedProvider = current.provider.flatMap { known.contains($0) ? $0 : nil }
        var marked = false

        var sections: [ModelPickerSection] = []
        for provider in options.authenticatedProviders {
            let providerText = "\(provider.slug) \(provider.name)".lowercased()
            var rows: [ModelPickerRow] = []
            for model in provider.models {
                let title = ModelDisplayName.displayName(model)
                let haystack = "\(model) \(title) \(providerText)".lowercased()
                guard tokens.allSatisfy(haystack.contains) else { continue }
                let providerFits = pinnedProvider.map { $0 == provider.slug } ?? true
                // Without a known provider the same model may appear under several: only the first is marked.
                let isCurrent = current.model.map { matches(model, $0) } == true && providerFits && !marked
                if isCurrent { marked = true }
                rows.append(ModelPickerRow(
                    providerSlug: provider.slug, model: model, title: title,
                    capabilities: provider.capabilities(of: model), isCurrent: isCurrent
                ))
            }
            if !rows.isEmpty { sections.append(ModelPickerSection(slug: provider.slug, title: provider.name, rows: rows)) }
        }
        // The provider serving the current model leads.
        if let lead = sections.firstIndex(where: { $0.rows.contains(where: \.isCurrent) }), lead > 0 {
            sections.insert(sections.remove(at: lead), at: 0)
        }
        return sections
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
