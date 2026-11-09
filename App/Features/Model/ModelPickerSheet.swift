import HermesCore
import SwiftUI

/// What the sheet changes.
enum ModelPickerMode {
    /// This chat's model, reasoning level and speed.
    case chat
    /// The profile default for new chats (Settings).
    case defaultModel
    /// The model one scheduled job runs with (the job editor).
    case cronJob
}

/// The model picker: authenticated providers as sections, search, capability badges, the current model checked.
/// In chat mode the reasoning level and fast mode of the current model sit above the list.
struct ModelPickerSheet: View {
    let mode: ModelPickerMode
    let catalog: ModelCatalog
    let profile: String?
    let current: CurrentModel
    /// A turn is streaming: a pick applies from the next one.
    var isTurnRunning = false
    var controls: ModelControls?
    let filter: ModelFilterStore
    let onPick: (ModelSelection) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(mode == .defaultModel ? "Default model" : "Model")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if let options = catalog.options(for: profile) {
                            NavigationLink {
                                ManageModelsView(options: options, filter: filter)
                            } label: {
                                Label("Edit Models", systemImage: "slider.horizontal.3")
                            }
                            .accessibilityIdentifier("model.manage")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("model.done")
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            await catalog.load(profile: profile)
            if let options = catalog.options(for: profile) { filter.seedKnown(from: options) }
        }
        .accessibilityIdentifier("model.picker")
    }

    @ViewBuilder
    private var content: some View {
        if let options = catalog.options(for: profile) {
            list(options)
        } else if catalog.hasFailed(profile), !catalog.isLoading(profile) {
            ContentUnavailableView {
                Label("Couldn't load models", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Hermes couldn't reach the model list on this gateway.")
            } actions: {
                Button("Try again") { Task { await catalog.load(profile: profile, force: true) } }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            placeholder
        }
    }

    /// The list until the catalog has arrived: the same sections and rows with sample models (redacted), the Thinking
    /// section and the search field where the real list has them.
    private var placeholder: some View {
        List {
            if mode == .chat, let controls, controls.supportsReasoning || controls.supportsFast {
                ThinkingSection(controls: controls)
            }
            ForEach(Self.sampleSections) { section in
                Section {
                    ForEach(section.rows) { ModelRow(row: $0) }
                } header: {
                    Text(section.title)
                }
            }
            .redacted(reason: .placeholder)
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .scrollDisabled(true)
        .allowsHitTesting(false)
        .accessibilityIdentifier("model.loading")
    }

    private static let sampleSections: [ModelPickerSection] = [
        ModelPickerSection(slug: "sample-a", title: "Anthropic", rows: [
            sampleRow("a", "claude-opus-4-5", "Opus 4.5", reasoning: true),
            sampleRow("a", "claude-sonnet-4-5", "Sonnet 4.5", reasoning: true),
            sampleRow("a", "claude-haiku-4-5", "Haiku 4.5"),
        ]),
        ModelPickerSection(slug: "sample-b", title: "OpenRouter", rows: [
            sampleRow("b", "google/gemini-3-pro", "Gemini 3 Pro", reasoning: true),
            sampleRow("b", "meta-llama/llama-4-maverick", "Llama 4 Maverick"),
        ]),
    ]

    private static func sampleRow(_ provider: String, _ model: String, _ title: String, reasoning: Bool = false) -> ModelPickerRow {
        ModelPickerRow(
            providerSlug: provider, model: model, title: title, capabilities: ModelCapabilities(reasoning: reasoning), isCurrent: false
        )
    }

    private func list(_ options: ModelOptions) -> some View {
        let sections = ModelPickerContent.sections(
            options: options, current: current, query: query, preferences: filter.preferences
        )
        let customCandidate = ModelVisibility.customCandidate(
            search: query, providers: filter.preferences.catalog(options.authenticatedProviders)
        )
        return List {
            if mode == .chat, let controls, controls.supportsReasoning || controls.supportsFast {
                ThinkingSection(controls: controls)
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        Button {
                            onPick(row.selection)
                            dismiss()
                        } label: {
                            ModelRow(row: row)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .leading) {
                            Button {
                                filter.toggleFavorite(provider: row.providerSlug, model: row.model)
                            } label: {
                                Label(row.isFavorite ? "Unfavorite" : "Favorite", systemImage: row.isFavorite ? "star.slash" : "star")
                            }
                            .tint(.yellow)
                        }
                        .contextMenu {
                            Button {
                                filter.toggleFavorite(provider: row.providerSlug, model: row.model)
                            } label: {
                                Label(
                                    row.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                                    systemImage: row.isFavorite ? "star.slash" : "star"
                                )
                            }
                        }
                        .accessibilityIdentifier("model.row.\(row.providerSlug)/\(row.model)")
                    }
                } header: {
                    Text(section.title)
                } footer: {
                    if section.id == sections.last?.id, isTurnRunning, mode == .chat {
                        Text("A model picked while Hermes is working applies from the next turn.")
                    }
                }
            }
            if let customCandidate {
                Section("Use “\(customCandidate)” as a custom model") {
                    ForEach(options.authenticatedProviders) { provider in
                        Button("With \(provider.name)") {
                            filter.addCustom(provider: provider.slug, model: customCandidate, in: options)
                            onPick(ModelSelection(provider: provider.slug, model: customCandidate))
                            dismiss()
                        }
                    }
                }
            } else if sections.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct ModelRow: View {
    let row: ModelPickerRow

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(row.displayTitle).font(.body).foregroundStyle(.primary)
                Text(row.model).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: Theme.Spacing.s)
            if row.capabilities.reasoning {
                Image(systemName: "brain").foregroundStyle(.secondary).accessibilityLabel("Reasoning")
            }
            if row.capabilities.fast {
                Image(systemName: "bolt.fill").foregroundStyle(.secondary).accessibilityLabel("Fast mode")
            }
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .foregroundStyle(Color.accentColor)
                .opacity(row.isCurrent ? 1 : 0)
                .accessibilityHidden(!row.isCurrent)
                .accessibilityLabel("Current")
        }
        .font(.footnote)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
    }
}

/// Reasoning level and fast mode of the chat's current model.
private struct ThinkingSection: View {
    let controls: ModelControls

    var body: some View {
        Section("Thinking") {
            if controls.supportsReasoning {
                Picker("Reasoning", selection: Binding(
                    get: { controls.effectiveReasoning },
                    set: { level in Task { await controls.setReasoning(level) } }
                )) {
                    ForEach(controls.reasoningLevels, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("model.reasoning")
            }
            if controls.supportsFast {
                Toggle("Fast mode", isOn: Binding(
                    get: { controls.fast },
                    set: { enabled in Task { await controls.setFast(enabled) } }
                ))
                .accessibilityIdentifier("model.fast")
            }
        }
    }
}
