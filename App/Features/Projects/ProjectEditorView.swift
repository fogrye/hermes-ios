import HermesCore
import SwiftUI

/// New Project / Edit Project: name, description, colour and glyph (Desktop's own swatches and glyph names), and the folders
/// with one primary. An edit saves only what changed.
struct ProjectEditorView: View {
    let request: ProjectEditorRequest
    let manager: ProjectsManager
    @Bindable var projects: ProjectsModel
    let agents: [BotProfile]
    @State private var draft: ProjectDraft
    @State private var folderText = ""
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    init(request: ProjectEditorRequest, manager: ProjectsManager, projects: ProjectsModel, agents: [BotProfile]) {
        self.request = request
        self.manager = manager
        self.projects = projects
        self.agents = agents
        switch request.kind {
        case let .new(draft): _draft = State(initialValue: draft)
        case let .edit(ref): _draft = State(initialValue: ProjectDraft(ref))
        }
    }

    private var isNew: Bool {
        if case .new = request.kind { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        ProjectAvatar(color: draft.color, glyph: draft.icon, size: 64)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    TextField("Name", text: $draft.name)
                        .accessibilityIdentifier("project.editor.name")
                    TextField("Description", text: $draft.description, axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityIdentifier("project.editor.description")
                } header: {
                    GraphiteHeader("Name")
                }
                .graphiteCard()
                Section { ColorSwatches(color: $draft.color) } header: { GraphiteHeader("Color") }.graphiteCard()
                Section { GlyphGrid(icon: $draft.icon) } header: { GraphiteHeader("Icon") }.graphiteCard()
                foldersSection
                if isNew, agents.count > 1 {
                    Section {
                        Picker("Agent", selection: $draft.profile) {
                            ForEach(agents) { bot in
                                Text(bot.title).tag(ProfileScope.normalized(bot.name))
                            }
                        }
                    } footer: {
                        Text("Added to this agent's project list.").foregroundStyle(Theme.ink3)
                    }
                    .graphiteCard()
                }
            }
.graphiteForm()
            .navigationTitle(isNew ? "New Project" : "Edit Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!draft.canSave || isSaving)
                        .accessibilityIdentifier("project.editor.save")
                }
            }
            .toast($projects.toast)
        }
        .tint(Theme.ink)
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSaving)
        .accessibilityIdentifier("project.editor")
    }

    private var foldersSection: some View {
        Section {
            ForEach(draft.folders) { folder in
                HStack(spacing: Theme.Spacing.m) {
                    Button {
                        draft.setPrimary(folder.path)
                    } label: {
                        Image(systemName: folder.isPrimary ? "star.fill" : "star")
                            .foregroundStyle(folder.isPrimary ? Theme.ink : Theme.ink3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(folder.isPrimary ? "Primary folder" : "Make primary folder")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ProjectPath.lastComponent(folder.path)).font(Font.meta(.subheadline)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(folder.path)
                            .font(Font.meta(.caption2))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                            .truncationMode(.head).fadeTruncation()
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("Remove", systemImage: "minus.circle", role: .destructive) { draft.removeFolder(folder.path) }
                }
                .accessibilityIdentifier("project.editor.folder")
            }
            HStack {
                TextField("Add a folder on the host", text: $folderText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(addFolder)
                    .accessibilityIdentifier("project.editor.folderField")
                Button("Add", systemImage: "plus.circle.fill", action: addFolder)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(Theme.ink)
                    .disabled(folderText.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("project.editor.addFolder")
            }
        } header: {
            GraphiteHeader("Folders")
        } footer: {
            Text("Paths on the Hermes host. New chats start in the starred folder.").foregroundStyle(Theme.ink3)
        }
        .graphiteCard()
    }

    private func addFolder() {
        if draft.addFolder(folderText) { folderText = "" }
    }

    private func save() {
        if !folderText.trimmingCharacters(in: .whitespaces).isEmpty { addFolder() }
        isSaving = true
        Task {
            let saved: ProjectInfo?
            switch request.kind {
            case .new: saved = await manager.create(draft)
            case let .edit(ref): saved = await manager.save(ref, draft: draft)
            }
            isSaving = false
            if saved != nil { dismiss() }
        }
    }
}

/// Desktop's 12 swatches (`hsl(H 68% 58%)`), "no colour", and, when the project has a colour that is none of them (written by
/// another client), that colour as the selected one so it is visible and stays unless the user picks another.
private struct ColorSwatches: View {
    @Binding var color: String?

    private var custom: String? {
        guard let color, !ProjectAppearance.swatchHues.contains(where: { ProjectAppearance.swatchCSS(hue: $0) == color })
        else { return nil }
        return color
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 12)], spacing: 12) {
            swatch(nil, label: "No color")
            if let custom { swatch(custom, label: "Current color") }
            ForEach(ProjectAppearance.swatchHues, id: \.self) { hue in
                swatch(ProjectAppearance.swatchCSS(hue: hue), label: Self.hueName(hue))
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    /// The nearest named colour of a swatch hue, for VoiceOver.
    private static func hueName(_ hue: Int) -> String {
        let names = ["Red", "Orange", "Yellow", "Lime", "Green", "Mint", "Cyan", "Blue", "Indigo", "Purple", "Magenta", "Pink"]
        let index = (hue / 30) % names.count
        return names[index]
    }

    private func swatch(_ css: String?, label: String) -> some View {
        let selected = color == css
        return Button {
            color = css
        } label: {
            ZStack {
                if let css {
                    Circle().fill(ProjectAppearance.color(css))
                } else {
                    Circle().fill(Theme.fill)
                    if !selected { Image(systemName: "circle.slash").foregroundStyle(Theme.ink3) }
                }
                if selected {
                    Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(css == nil ? Theme.ink : .white)
                }
            }
            .frame(width: 36, height: 36)
            .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.5 : 0), lineWidth: 2).padding(-4))
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Desktop's curated glyphs (drawn as SF Symbols, written as the codicon names), "no icon", and the project's own glyph when
/// it is none of those.
private struct GlyphGrid: View {
    @Binding var icon: String?

    private var custom: String? {
        guard let icon, !ProjectAppearance.glyphs.contains(where: { $0.name == icon }) else { return nil }
        return icon
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 10)], spacing: 10) {
            cell(nil, symbol: "circle.slash", label: "No icon")
            if let custom { cell(custom, symbol: "folder.fill", label: custom) }
            ForEach(ProjectAppearance.glyphs, id: \.name) { glyph in
                cell(glyph.name, symbol: glyph.symbol, label: glyph.name.replacingOccurrences(of: "-", with: " ").capitalized)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    private func cell(_ name: String?, symbol: String, label: String) -> some View {
        let selected = icon == name
        return Button {
            icon = name
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .background(selected ? Theme.ink.opacity(0.12) : Theme.fill, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink.opacity(selected ? 0.7 : 0), lineWidth: 1.5))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
