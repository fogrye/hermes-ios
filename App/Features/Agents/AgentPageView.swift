import HermesCore
import PhotosUI
import SwiftUI

/// The colors an agent's avatar can take (nil: the automatic color derived from its name).
enum AgentPalette {
    nonisolated static let hexes = [
        "#E5484D", "#F76B15", "#F5A524", "#30A46C", "#12A594", "#0090FF", "#3E63DD", "#8E4EC6", "#D6409F", "#697177",
    ]
}

/// An agent's page. Same screen for every agent; the default one has no Delete.
///
/// Every row exists from the first frame: values that are still on their way show as redacted placeholders of the same
/// size and are replaced in place.
struct AgentPageView: View {
    @Bindable var model: AgentPageViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.newAgent) private var newAgent
    @FocusState private var focus: Field?
    @State private var titleDraft = ""
    @State private var descriptionDraft = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var emojiDraft = ""
    @State private var isNamingSection = false
    @State private var newSectionName = ""

    private enum Field: Hashable { case title, description, emoji }

    var body: some View {
        Form {
            header
            modelSection
            behaviorSection
            lookSection
            duplicateSection
            if !model.isDefault { deleteSection }
        }
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            syncDrafts()
            await model.revalidate()
        }
        .refreshable { await model.load() }
        .animation(.easeOut(duration: 0.2), value: model.hasLoaded)
        .toast($model.toast)
        .onChange(of: model.bot) { syncDrafts() }
        .onChange(of: focus) { old, _ in
            switch old {
            case .title: Task { await model.commitTitle(titleDraft) }
            case .description: Task { await model.commitDescription(descriptionDraft) }
            case .emoji: Task { await model.setEmoji(emojiDraft) }
            case nil: break
            }
        }
        .onChange(of: model.isDeleted) { _, deleted in if deleted { dismiss() } }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await choosePhoto(item) }
        }
        .sheet(isPresented: $model.isPickingModel) {
            ModelPickerSheet(
                mode: .defaultModel, catalog: model.catalog, profile: model.scope, current: model.modelSelection,
                filter: model.filter,
                onPick: { selection in Task { await model.pickModel(selection) } }
            )
        }
        .alert(
            "Change the model?",
            isPresented: Binding(get: { model.modelConfirmation != nil }, set: { if !$0 { model.modelConfirmation = nil } }),
            presenting: model.modelConfirmation
        ) { _ in
            Button("Use model") { Task { await model.confirmModel() } }
                .accessibilityIdentifier("agent.model.confirm")
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
        .alert(
            "Model not changed",
            isPresented: Binding(get: { model.modelError != nil }, set: { if !$0 { model.modelError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.modelError ?? "")
        }
        // An alert, centred on the screen: a confirmation dialog anchors to the button that opened it (a popover on newer
        // systems), which for a button in a form row can land anywhere.
        .alert("Delete \(model.title)?", isPresented: $model.isConfirmingDelete) {
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("agent.delete.cancel")
            Button("Delete Agent", role: .destructive) { Task { await model.confirmDelete() } }
                .accessibilityIdentifier("agent.delete.confirm")
        } message: {
            Text("Its chats, memory, skills and settings are removed from Hermes. This cannot be undone.")
        }
        .alert(
            "Agent not deleted",
            isPresented: Binding(get: { model.deleteError != nil }, set: { if !$0 { model.deleteError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.deleteError ?? "")
        }
        .alert("New Section", isPresented: $isNamingSection) {
            TextField("Name", text: $newSectionName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { await model.createSectionAndFile(named: newSectionName) } }
                .disabled(newSectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .accessibilityIdentifier("agent.page")
    }

    // MARK: Header

    private var header: some View {
        Section {
            HStack {
                Spacer()
                AvatarView(name: model.title, image: model.avatar, look: model.look, size: 80)
                Spacer()
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
            .padding(.vertical, Theme.Spacing.m)
            LabeledContent("Name") {
                TextField(model.isDefault ? "Hermes" : model.name, text: $titleDraft)
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: .title)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .accessibilityIdentifier("agent.title")
            }
            LabeledContent("Handle") {
                Text(model.handle).foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("Description").font(.footnote).foregroundStyle(.secondary)
                TextField("What is this agent for?", text: $descriptionDraft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focus, equals: .description)
                    .accessibilityIdentifier("agent.description")
            }
        }
    }

    // MARK: Model

    private var modelSection: some View {
        Section {
            Button { model.isPickingModel = true } label: {
                LabeledContent("Model") {
                    HStack(spacing: Theme.Spacing.xs) {
                        value(model.modelTitle, placeholder: "model name")
                        if model.isSavingModel {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isSavingModel)
            .accessibilityIdentifier("agent.model")
            row("Provider", model.modelProvider, placeholder: "provider")
            row("Context length", model.contextLength, placeholder: "1,000,000 tokens")
            if model.supportsReasoning { reasoningRow }
        } header: {
            Text("Model")
        } footer: {
            Text("Used for new chats with this agent.")
        }
    }

    @ViewBuilder private var reasoningRow: some View {
        if let level = model.reasoning {
            Picker("Reasoning", selection: Binding(get: { level }, set: { effort in Task { await model.setReasoning(effort) } })) {
                ForEach(model.reasoningLevels, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("agent.reasoning")
        } else {
            LabeledContent("Reasoning") {
                if model.hasLoaded { Text("—").foregroundStyle(.secondary) } else { Text("Medium").redacted(reason: .placeholder) }
            }
        }
    }

    // MARK: Instructions, skills, tools

    private var behaviorSection: some View {
        Section("Behavior") {
            NavigationLink {
                InstructionsEditorHost(page: model)
            } label: {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text("Instructions")
                    if let preview = model.instructionsPreview {
                        Text(preview).font(.subheadline).foregroundStyle(.secondary).fadeTruncation().lineLimit(1)
                    } else if model.hasLoaded {
                        Text("None").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("You are Hermes Agent").font(.subheadline).redacted(reason: .placeholder)
                    }
                }
            }
            .accessibilityIdentifier("agent.instructions")
            NavigationLink(value: MemoryRoute(name: model.name)) {
                Text("Memory")
            }
            .accessibilityIdentifier("agent.memory")
            NavigationLink {
                AgentSkillsView(model: model)
            } label: {
                LabeledContent("Skills") { count(model.enabledSkillCount, of: model.skills?.count, placeholder: "12 of 43 on") }
            }
            .accessibilityIdentifier("agent.skills")
            NavigationLink {
                AgentToolsView(model: model)
            } label: {
                LabeledContent("Tools") { count(model.enabledToolsetCount, of: model.toolsets?.count, placeholder: "12 of 19 on") }
            }
            .accessibilityIdentifier("agent.tools")
        }
    }

    @ViewBuilder private func count(_ on: Int?, of total: Int?, placeholder: String) -> some View {
        if let on, let total {
            Text("\(on) of \(total) on")
        } else if model.hasLoaded {
            Text("—").foregroundStyle(.secondary)
        } else {
            Text(placeholder).redacted(reason: .placeholder)
        }
    }

    // MARK: Look

    private var lookSection: some View {
        let hasPhoto = model.hasPhoto
        return Section {
            shapes
            if model.shape.isFace {
                Button { Task { await model.setShape(.face(seed: AvatarFaceSeed.random(), kind: nil)) } } label: {
                    Label("New Face", systemImage: "dice")
                }
                .accessibilityIdentifier("agent.face.shuffle")
            }
            swatches
            LabeledContent("Emoji") {
                TextField("Initials", text: $emojiDraft)
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: .emoji)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .accessibilityIdentifier("agent.emoji")
            }
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label(hasPhoto ? "Change Photo" : "Choose Photo", systemImage: "photo")
            }
            .disabled(model.isUpdatingAvatar)
            .accessibilityIdentifier("agent.photo")
            if model.hasPhoto {
                Button("Remove Photo", role: .destructive) { Task { await model.removePhoto() } }
                    .disabled(model.isUpdatingAvatar)
                    .accessibilityIdentifier("agent.photo.remove")
            }
            sectionMenu
            Toggle("Pinned", isOn: Binding(get: { model.isPinned }, set: { value in Task { await model.setPinned(value) } }))
                .accessibilityIdentifier("agent.pinned")
            Toggle("Hidden", isOn: Binding(get: { model.isHidden }, set: { value in Task { await model.setHidden(value) } }))
                .accessibilityIdentifier("agent.hidden")
        } header: {
            Text("In Bots")
        } footer: {
            Text("Hidden agents leave the Bots tab but stay here.")
        }
    }

    /// The shapes an agent can take (Desktop's, plus a generated face), drawn in its own color.
    private var shapes: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.m) {
                ForEach(AvatarShape.pickerShapes, id: \.wire) { shape in
                    let selected = model.shape.sameFamily(as: shape)
                    Button {
                        Task { await model.setShape(shape) }
                    } label: {
                        AvatarView(
                            name: model.title, image: nil, color: model.look.color, size: 40, shape: shape,
                            emoji: model.emoji, seed: model.name
                        )
                        .overlay(
                            AvatarOutline(shape: shape, seed: model.name).stroke(Color.primary, lineWidth: selected ? 2.5 : 0).padding(-4)
                        )
                        .padding(6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(shape.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("agent.shape.\(shape.isFace ? "face" : shape.wire)")
                }
            }
            .padding(.vertical, Theme.Spacing.xs)
        }
        .accessibilityIdentifier("agent.shapes")
    }

    private var sectionMenu: some View {
        Menu {
            Button { Task { await model.setSection(nil) } } label: {
                model.section == nil ? Label("None", systemImage: "checkmark") : Label("None", systemImage: "tray")
            }
            ForEach(model.sections) { section in
                Button { Task { await model.setSection(section) } } label: {
                    Label(section.name, systemImage: model.section?.id == section.id ? "checkmark" : "folder")
                }
            }
            Divider()
            Button { newSectionName = ""; isNamingSection = true } label: { Label("New Section…", systemImage: "folder.badge.plus") }
        } label: {
            LabeledContent("Section") {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(model.section?.name ?? "None")
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .accessibilityIdentifier("agent.section")
    }

    private var swatches: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.m) {
                swatch(hex: nil)
                ForEach(AgentPalette.hexes, id: \.self) { swatch(hex: $0) }
            }
            .padding(.vertical, Theme.Spacing.xs)
        }
        .accessibilityIdentifier("agent.colors")
    }

    private func swatch(hex: String?) -> some View {
        let fill = hex.flatMap(Color.init(hex:)) ?? Color.avatarColor(for: model.title)
        let selected = model.colorHex?.lowercased() == hex?.lowercased()
        return Button {
            Task { await model.setColor(hex) }
        } label: {
            Circle().fill(fill)
                .frame(width: 32, height: 32)
                .overlay {
                    if hex == nil { Image(systemName: "wand.and.stars").font(.footnote).foregroundStyle(.white) }
                }
                .overlay(Circle().strokeBorder(Color.primary, lineWidth: selected ? 2.5 : 0).padding(-4))
                .padding(4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hex == nil ? "Automatic color" : "Color \(hex ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("agent.color.\(hex?.dropFirst() ?? "auto")")
    }

    // MARK: Delete

    private var duplicateSection: some View {
        Section {
            Button { newAgent(cloneFrom: model.name) } label: {
                Label("Duplicate Agent", systemImage: "plus.square.on.square")
            }
            .accessibilityIdentifier("agent.duplicate")
        } footer: {
            Text("Copies this agent's settings, skills, instructions and memory.")
        }
    }

    private var deleteSection: some View {
        Section {
            Button("Delete Agent", role: .destructive) { model.requestDelete() }
                .frame(maxWidth: .infinity)
                .disabled(model.isDeleting)
                .accessibilityIdentifier("agent.delete")
        }
    }

    // MARK: Helpers

    private func syncDrafts() {
        if focus != .title { titleDraft = model.bot?.meta?.title ?? "" }
        if focus != .description { descriptionDraft = model.agentDescription }
        if focus != .emoji { emojiDraft = model.emoji ?? "" }
    }

    private func choosePhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let photo = await AvatarImageEncoder.encode(from: data)
        else {
            model.toast = .error("Couldn't read that photo.")
            return
        }
        await model.setPhoto(photo.data, mimeType: photo.mimeType)
    }

    /// A value row: the value, a placeholder while the first load is out, "—" when the server had none.
    private func row(_ title: String, _ value: String?, placeholder: String) -> some View {
        LabeledContent(title) { self.value(value, placeholder: placeholder) }
    }

    @ViewBuilder private func value(_ text: String?, placeholder: String) -> some View {
        if let text {
            Text(text)
        } else if model.hasLoaded {
            Text("—").foregroundStyle(.secondary)
        } else {
            Text(placeholder).redacted(reason: .placeholder)
        }
    }
}
