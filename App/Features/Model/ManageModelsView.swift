import HermesCore
import SwiftUI

/// Edit Models: which models the picker lists. A switch per provider and per model, search over id, provider and display
/// name, stars for Favorites, typed-in custom ids, and a way back to the curated defaults. Choices stay on this device.
struct ManageModelsView: View {
    let options: ModelOptions
    let filter: ModelFilterStore

    @State private var query = ""
    @State private var isConfirmingReset = false

    var body: some View {
        let sections = ModelPickerContent.manageSections(options: options, preferences: filter.preferences, query: query)
        let candidate = ModelVisibility.customCandidate(
            search: query, providers: filter.preferences.catalog(options.authenticatedProviders)
        )
        List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        ManageRow(row: row, filter: filter, options: options)
                    }
                } header: {
                    ProviderHeader(section: section, filter: filter, options: options)
                }
            }
            if let candidate {
                Section("Add “\(candidate)” as a custom model") {
                    ForEach(options.authenticatedProviders) { provider in
                        Button("Add to \(provider.name)") {
                            filter.addCustom(provider: provider.slug, model: candidate, in: options)
                            query = ""
                        }
                    }
                }
            } else if sections.isEmpty {
                ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Edit Models")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Reset to Defaults") { isConfirmingReset = true }
                    .accessibilityIdentifier("model.manage.reset")
            }
        }
        .confirmationDialog("Reset the model list?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("Reset to Defaults", role: .destructive) { filter.resetVisibility(in: options) }
                .accessibilityIdentifier("model.manage.reset.confirm")
        } message: {
            Text("Hermes shows its suggested models again. Favorites and custom models stay.")
        }
    }
}

private struct ProviderHeader: View {
    let section: ModelManageSection
    let filter: ModelFilterStore
    let options: ModelOptions

    var body: some View {
        Toggle(isOn: Binding(
            get: { section.isOn },
            set: { filter.setProviderVisible($0, provider: section.slug, in: options) }
        )) {
            Text(section.title).textCase(nil).font(.subheadline.weight(.semibold))
        }
        .accessibilityIdentifier("model.manage.provider.\(section.slug)")
    }
}

private struct ManageRow: View {
    let row: ModelManageRow
    let filter: ModelFilterStore
    let options: ModelOptions

    var body: some View {
        Toggle(isOn: Binding(
            get: { row.isVisible },
            set: { _ in filter.toggleVisibility(provider: row.providerSlug, model: row.model, in: options) }
        )) {
            HStack(spacing: Theme.Spacing.s) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text(row.title)
                    Text(row.model).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if row.isFavorite {
                    Image(systemName: "star.fill").font(.footnote).foregroundStyle(.yellow).accessibilityLabel("Favorite")
                }
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                filter.toggleFavorite(provider: row.providerSlug, model: row.model)
            } label: {
                Label(row.isFavorite ? "Unfavorite" : "Favorite", systemImage: row.isFavorite ? "star.slash" : "star")
            }
            .tint(.yellow)
        }
        .swipeActions(edge: .trailing) {
            if row.isCustom {
                Button(role: .destructive) {
                    filter.removeCustom(provider: row.providerSlug, model: row.model)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            Button {
                filter.toggleFavorite(provider: row.providerSlug, model: row.model)
            } label: {
                Label(row.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: row.isFavorite ? "star.slash" : "star")
            }
        }
        .accessibilityIdentifier("model.manage.row.\(row.model)")
    }
}
