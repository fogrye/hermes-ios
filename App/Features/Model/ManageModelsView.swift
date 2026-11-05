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
                    ProviderRow(section: section, filter: filter, options: options)
                    ForEach(section.rows) { row in
                        ManageRow(row: row, filter: filter, options: options)
                    }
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

/// The provider's master row: name, "3 of 14 shown" and a switch. The whole row flips it (on → provider hidden outright,
/// off or partial → every model shown); while only some models show, "Show All" is one tap away.
private struct ProviderRow: View {
    let section: ModelManageSection
    let filter: ModelFilterStore
    let options: ModelOptions

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button {
                filter.setProviderVisible(section.isPartial || !section.isOn, provider: section.slug, in: options)
            } label: {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text(section.title).font(.headline)
                    Text(section.summary).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(section.isPartial ? "Partially on" : (section.isOn ? "On" : "Off"))
            .accessibilityIdentifier("model.manage.provider.\(section.slug)")

            if section.isPartial {
                Button("Show All") { filter.setProviderVisible(true, provider: section.slug, in: options) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("model.manage.provider.\(section.slug).all")
            }
            Toggle("\(section.title) models", isOn: Binding(
                get: { section.isOn },
                set: { filter.setProviderVisible($0, provider: section.slug, in: options) }
            ))
            .labelsHidden()
            .opacity(section.isPartial ? 0.6 : 1)
        }
        .frame(minHeight: 44)
        .sensoryFeedback(.selection, trigger: section.shownCount)
        .swipeActions(edge: .leading) {
            Button(section.isOn ? "Hide All" : "Show All") {
                filter.setProviderVisible(!section.isOn, provider: section.slug, in: options)
            }
            .tint(section.isOn ? .gray : .accentColor)
        }
    }
}

/// One model: the whole row (not just a switch) shows or hides it; the star is its own 44pt button.
private struct ManageRow: View {
    let row: ModelManageRow
    let filter: ModelFilterStore
    let options: ModelOptions

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Button {
                filter.toggleVisibility(provider: row.providerSlug, model: row.model, in: options)
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: row.isVisible ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(row.isVisible ? Color.accentColor : Color.secondary)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(row.title)
                        Text(row.model).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(row.isVisible ? "On" : "Off")
            .accessibilityIdentifier("model.manage.row.\(row.model)")

            Button {
                filter.toggleFavorite(provider: row.providerSlug, model: row.model)
            } label: {
                Image(systemName: row.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(row.isFavorite ? Color.yellow : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.isFavorite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityIdentifier("model.manage.star.\(row.model)")
        }
        .sensoryFeedback(.selection, trigger: row.isVisible)
        .sensoryFeedback(.selection, trigger: row.isFavorite)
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
    }
}
