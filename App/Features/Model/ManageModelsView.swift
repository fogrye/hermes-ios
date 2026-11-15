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
        ModelCardScroll(query: $query, searchHeight: 40, searchRadius: 20) {
            ForEach(sections) { section in
                GraphiteCard {
                    ProviderRow(section: section, filter: filter, options: options)
                    ForEach(section.rows) { row in
                        ManageRow(row: row, filter: filter, options: options)
                    }
                }
            }
            if let candidate {
                ModelCardGroup(title: "Add “\(candidate)” as a custom model") {
                    ForEach(options.authenticatedProviders) { provider in
                        Button {
                            filter.addCustom(provider: provider.slug, model: candidate, in: options)
                            query = ""
                        } label: {
                            Text("Add to \(provider.name)")
                                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if sections.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("Edit Models")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Reset") { isConfirmingReset = true }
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

/// The provider's master row: name, "3 of 14 shown" and one switch. On while any model shows. The whole row flips it:
/// hidden → every model shown, shown (fully or partly) → the provider hidden.
private struct ProviderRow: View {
    let section: ModelManageSection
    let filter: ModelFilterStore
    let options: ModelOptions

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(section.title).font(.system(.body, weight: .semibold))
                Text(section.summary).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: Theme.Spacing.s)
            Toggle("\(section.title) models", isOn: binding).labelsHidden()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 58)
        .contentShape(.rect)
        .onTapGesture { binding.wrappedValue.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(section.isOn ? "On" : "Off")
        .accessibilityAction { binding.wrappedValue.toggle() }
        .accessibilityIdentifier("model.manage.provider.\(section.slug)")
        .sensoryFeedback(.selection, trigger: section.shownCount)
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { section.isOn },
            set: { filter.setProviderVisible($0, provider: section.slug, in: options) }
        )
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
                    ZStack {
                        Circle().strokeBorder(row.isVisible ? Theme.ink : Theme.ink3, lineWidth: 1.5)
                        if row.isVisible {
                            Circle().fill(Theme.ink)
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ground)
                        }
                    }
                    .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(row.title).font(.body).foregroundStyle(row.isVisible ? Theme.ink : Theme.ink2)
                        Text(row.model).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.ink3)
                            .lineLimit(1).fadeMiddleTruncation()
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
                    .foregroundStyle(row.isFavorite ? Theme.ink : Theme.ink3)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.isFavorite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityIdentifier("model.manage.star.\(row.model)")
        }
        .padding(.leading, 14)
        .sensoryFeedback(.selection, trigger: row.isVisible)
        .sensoryFeedback(.selection, trigger: row.isFavorite)
        .contextMenu {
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
