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
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: {
                            Image(systemName: "checkmark").font(.system(size: 16, weight: .bold))
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.ink)
                        .accessibilityLabel("Done")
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
                    .buttonStyle(.borderedProminent).tint(Theme.fill).foregroundStyle(Theme.ink)
            }
        } else {
            placeholder
        }
    }

    /// The list until the catalog has arrived: the same sections and rows with sample models (redacted), the Thinking
    /// section and the search field where the real list has them.
    private var placeholder: some View {
        ModelCardScroll(query: $query, searchHeight: 42, searchRadius: 12) {
            if mode == .chat, let controls, controls.supportsReasoning || controls.supportsFast {
                ThinkingSection(controls: controls)
            }
            ForEach(Self.sampleSections) { section in
                ModelCardGroup(title: section.title) {
                    ForEach(section.rows) { ModelRow(row: $0) }
                }
            }
            .redacted(reason: .placeholder)
        }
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

    private func footerSection(_ options: ModelOptions) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.l) {
            if isTurnRunning, mode == .chat {
                Text("A model picked while Hermes is working applies from the next turn.")
            }
            Spacer(minLength: 0)
            NavigationLink {
                ManageModelsView(options: options, filter: filter)
            } label: {
                Text("Edit Models").font(.system(.footnote, weight: .medium)).foregroundStyle(Theme.signalInk)
            }
            .accessibilityIdentifier("model.manage")
        }
        .font(.footnote)
        .foregroundStyle(Theme.ink3)
        .padding(.horizontal, 4)
    }

    private func list(_ options: ModelOptions) -> some View {
        let sections = ModelPickerContent.sections(
            options: options, current: current, query: query, preferences: filter.preferences
        )
        let customCandidate = ModelVisibility.customCandidate(
            search: query, providers: filter.preferences.catalog(options.authenticatedProviders)
        )
        return ModelCardScroll(query: $query, searchHeight: 42, searchRadius: 12) {
            if mode == .chat, let controls, controls.supportsReasoning || controls.supportsFast {
                ThinkingSection(controls: controls)
            }
            ForEach(sections) { section in
                ModelCardGroup(title: section.title) {
                    ForEach(section.rows) { row in
                        Button {
                            onPick(row.selection)
                            dismiss()
                        } label: {
                            ModelRow(row: row)
                        }
                        .buttonStyle(.plain)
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
                }
            }
            footerSection(options)
            if let customCandidate {
                ModelCardGroup(title: "Use “\(customCandidate)” as a custom model") {
                    ForEach(options.authenticatedProviders) { provider in
                        Button {
                            filter.addCustom(provider: provider.slug, model: customCandidate, in: options)
                            onPick(ModelSelection(provider: provider.slug, model: customCandidate))
                            dismiss()
                        } label: {
                            Text("With \(provider.name)")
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
    }
}

private struct ModelRow: View {
    let row: ModelPickerRow

    private var title: some View {
        Text(row.displayTitle)
            .font(.system(.subheadline, design: .monospaced, weight: row.isCurrent ? .semibold : .regular))
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .fadeTruncation()
    }

    private var identifier: some View {
        Text(row.model)
            .font(.footnote)
            .foregroundStyle(Theme.ink3)
            .lineLimit(1)
            .fadeTruncation()
    }

    var body: some View {
        HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    title.fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                    identifier.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    title
                    identifier
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .foregroundStyle(Theme.ink)
                .opacity(row.isCurrent ? 1 : 0)
                .accessibilityHidden(!row.isCurrent)
                .accessibilityLabel("Current")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
    }
}

/// Reasoning level and fast mode of the chat's current model.
private struct ThinkingSection: View {
    let controls: ModelControls

    var body: some View {
        ModelCardGroup(title: "Thinking") {
            if controls.supportsReasoning {
                let levels = controls.reasoningLevels
                GraphiteSegmented(
                    items: levels.map { (id: $0, title: levels.count <= 4 ? $0.title : $0.shortLabel) },
                    selection: Binding(
                        get: { controls.effectiveReasoning },
                        set: { level in Task { await controls.setReasoning(level) } }
                    ),
                    fontSize: 14, trackRadius: 11, thumbRadius: 8,
                    identifier: "model.reasoning"
                )
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
            if controls.supportsFast {
                Toggle("Fast mode", isOn: Binding(
                    get: { controls.fast },
                    set: { enabled in Task { await controls.setFast(enabled) } }
                ))
                .padding(.horizontal, 14).frame(minHeight: 48)
                .accessibilityIdentifier("model.fast")
            }
        }
    }
}

/// The 40 pt rounded fill search field of the model boards (the system search bar is not in the design).
struct ModelSearchField: View {
    @Binding var text: String
    var height: CGFloat = 40
    var radius: CGFloat = 20

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "magnifyingglass").font(.subheadline).foregroundStyle(Theme.ink2)
            TextField("Search models", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("model.search")
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3).frame(width: 32, height: height).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
    }
}

/// A section: 13pt semibold header over a hairline-bordered card whose rows have full-width 0.5 pt separators.
struct ModelCardGroup<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).sectionHeaderStyle().padding(.horizontal, 4)
            GraphiteCard { content }
        }
    }
}

/// The model sheets' body: the search field pinned above a scroll of cards on the ground.
struct ModelCardScroll<Content: View>: View {
    @Binding var query: String
    var searchHeight: CGFloat
    var searchRadius: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) { content }
                .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .background(Theme.ground)
        .safeAreaInset(edge: .top, spacing: 0) {
            ModelSearchField(text: $query, height: searchHeight, radius: searchRadius).background(Theme.ground)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

extension View {
    /// An inset-grouped list on the graphite ground with surface cards, hairline-bordered by the row separators.
    /// 13pt semibold ink2 section header, not uppercase.
    func sectionHeaderStyle() -> some View {
        font(.system(.footnote, weight: .semibold)).foregroundStyle(Theme.ink2).textCase(nil)
    }

}
