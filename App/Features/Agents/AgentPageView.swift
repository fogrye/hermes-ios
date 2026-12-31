import HermesCore
import HermesMedia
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
    /// The agent's memory, for the usage bars (nil: empty bars).
    var memory: MemoryViewModel?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.newAgent) private var newAgent
    @Environment(\.openChat) private var openChat
    @FocusState private var focus: Field?
    @State private var titleDraft = ""
    @State private var descriptionDraft = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var emojiDraft = ""
    @State private var isNamingSection = false
    @State private var newSectionName = ""
    @State private var showsDetails = false

    private enum Field: Hashable { case title, description, emoji }

    var body: some View {
        Form {
            header
            behaviorSection
            memorySection
            inBotsSection
            lookSection
            duplicateSection
            if !model.isDefault { deleteSection }
        }
        .graphiteForm()
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            syncDrafts()
            async let page: Void = model.revalidate()
            async let usage: Void = memory?.revalidate() ?? ()
            _ = await (page, usage)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showsDetails = true } label: { Label("Edit Details", systemImage: "pencil") }
                        .accessibilityIdentifier("agent.editDetails")
                    Button { newAgent(cloneFrom: model.name) } label: { Label("Duplicate Agent", systemImage: "plus.square.on.square") }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Agent options")
                .accessibilityIdentifier("agent.options")
            }
        }
        .sheet(isPresented: $showsDetails) { detailsSheet }
        .refreshable { await model.load() }
        .animation(.easeOut(duration: 0.2), value: model.hasLoaded)
        .toast($model.toast)
        .onChange(of: model.bot) { syncDrafts() }
        .onChange(of: focus) { old, _ in
            switch old {
            case .title, .description: break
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
        ) { confirmation in
            Button("Use model") { Task { await model.confirmModel(confirmation) } }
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

    /// The hero: avatar with its status, name, "@handle · status", the description, and the two ways into a chat.
    @ViewBuilder private var header: some View {
        Section {
            VStack(spacing: Theme.Spacing.s + 2) {
                AvatarView(name: model.title, image: model.avatar, look: model.look, size: 84)
                    .overlay(alignment: .bottomTrailing) {
                        if model.bot?.isWorking == true {
                            ZStack {
                                Circle().fill(Theme.ground).frame(width: 22, height: 22)
                                StatusDot(color: Theme.working, pulsing: true, size: 15).frame(width: 15, height: 15)
                            }
                            .offset(x: 3, y: 3)
                        }
                    }
                VStack(spacing: Theme.Spacing.xxs) {
                    Text(model.title)
                        .font(.system(.title, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("agent.hero.title")
                    Text("\(model.handle) · \(model.bot?.isWorking == true ? "working" : "idle")").graphiteMeta(.footnote)
                }
                if !model.agentDescription.isEmpty {
                    Text(model.agentDescription)
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                HStack(spacing: Theme.Spacing.s) {
                    Button { openChat(.newChat(profile: model.name)) } label: {
                        heroButton(fill: Theme.ink, label: Color(.systemBackground)) {
                            Label("New chat", systemImage: "square.and.pencil")
                        }
                    }
                    .accessibilityIdentifier("agent.newChat")
                    if let bot = model.bot {
                        Button { openChat(.bot(bot)) } label: {
                            heroButton(fill: Theme.fill, label: Theme.ink) { Text("Bot Chat") }
                        }
                        .accessibilityIdentifier("agent.botChat")
                    } else {
                        heroButton(fill: Theme.fill, label: Theme.ink) { Text("Bot Chat") }.opacity(0.4)
                    }
                }
                // Borderless: two buttons in one form row each fire on their own (plain fired both on any tap).
                .buttonStyle(.borderless)
                .padding(.top, Theme.Spacing.xs)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
            .padding(.vertical, Theme.Spacing.m)
        }
    }

    private func heroButton<Content: View>(fill: Color, label: Color, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.body.weight(.semibold))
            .foregroundStyle(label)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
    }

    /// Name and description, edited from the "…" menu (the handle is the profile name and does not change). Cancel drops the
    /// edit, Save stores it.
    private var detailsSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    AvatarView(name: model.title, image: model.avatar, look: model.look, size: 72)
                        .padding(.top, 6).padding(.bottom, 18)
                    VStack(alignment: .leading, spacing: 6) {
                        GraphiteCard {
                            HStack(spacing: 12) {
                                Text("Name").font(.callout).frame(width: 92, alignment: .leading)
                                TextField(model.isDefault ? "Hermes" : model.name, text: $titleDraft)
                                    .font(.callout)
                                    .multilineTextAlignment(.trailing)
                                    .focused($focus, equals: .title)
                                    .submitLabel(.done)
                                    .onSubmit { focus = nil }
                                    .accessibilityIdentifier("agent.title")
                            }
                            .padding(.horizontal, 14).frame(minHeight: 50)
                            HStack(spacing: 12) {
                                Text("Handle").font(.callout).frame(width: 92, alignment: .leading)
                                Text(model.handle).font(.system(.footnote, design: .monospaced)).foregroundStyle(Theme.ink3)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .textSelection(.enabled)
                            }
                            .padding(.horizontal, 14).frame(minHeight: 50)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Description").font(.footnote).foregroundStyle(Theme.ink2)
                                TextField("What is this agent for?", text: $descriptionDraft, axis: .vertical)
                                    .font(.callout)
                                    .lineSpacing(3)
                                    .lineLimit(3...6)
                                    .focused($focus, equals: .description)
                                    .accessibilityIdentifier("agent.description")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 14)
                        }
                        Text("The handle is the agent\u{2019}s profile name on Hermes and stays the same. "
                             + "Mention it with @ in group chats.")
                            .font(.footnote).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.ground)
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { focus = nil; showsDetails = false }.accessibilityIdentifier("agent.details.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let (title, description) = (titleDraft, descriptionDraft)
                        focus = nil
                        showsDetails = false
                        Task {
                            await model.commitTitle(title)
                            await model.commitDescription(description)
                        }
                    }
                    .graphiteSaveCapsule()
                    .accessibilityIdentifier("agent.details.save")
                }
            }
        }
        .presentationDetents([.large])
        // A swipe down or Cancel drops the edit.
        .onDisappear { resetDetailsDrafts() }
    }

    private func resetDetailsDrafts() {
        titleDraft = model.bot?.meta?.title ?? ""
        descriptionDraft = model.agentDescription
    }

    // MARK: Behavior

    /// A tappable row of a card: label, a value (mono for technical ones), the chevron.
    private func linkRow(_ title: String, _ text: String?, mono: Bool, placeholder: String) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(title).layoutPriority(1)
            Spacer(minLength: Theme.Spacing.s)
            if let text {
                Text(text).font(mono ? Font.meta(.footnote) : .subheadline).foregroundStyle(Theme.ink2).fadeTruncation().lineLimit(1)
            } else if model.hasLoaded {
                Text("—").foregroundStyle(Theme.ink2)
            } else {
                Text(placeholder).font(mono ? Font.meta(.footnote) : .subheadline).redacted(reason: .placeholder)
            }
        }
    }

    private var behaviorSection: some View {
        Section {
            Button { model.isPickingModel = true } label: {
                HStack(spacing: Theme.Spacing.s) {
                    linkRow("Model", model.modelTitle, mono: true, placeholder: "model name")
                    if model.isSavingModel {
                        ProgressView().controlSize(.small)
                    } else {
                        chevron
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isSavingModel)
            .accessibilityIdentifier("agent.model")
            if model.supportsReasoning { reasoningRow }
            NavigationLink {
                InstructionsEditorHost(page: model)
            } label: {
                linkRow("Instructions", "SOUL.md", mono: true, placeholder: "SOUL.md")
            }
            .accessibilityIdentifier("agent.instructions")
            NavigationLink {
                AgentSkillsView(model: model)
            } label: {
                linkRow(
                    "Skills", model.enabledSkillCount.flatMap { on in model.skills.map { "\(on) of \($0.count) on" } }, mono: false,
                    placeholder: "12 of 43 on"
                )
            }
            .accessibilityIdentifier("agent.skills")
            NavigationLink {
                AgentToolsView(model: model)
            } label: {
                linkRow("Tools", toolsSummary, mono: true, placeholder: "web · files · terminal")
            }
            .accessibilityIdentifier("agent.tools")
        } header: {
            GraphiteHeader("Behavior")
        } footer: {
            Text("Used for new chats with this agent.")
        }
        .graphiteCard()
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Color(.tertiaryLabel))
    }

    /// "web · files · terminal": the enabled toolsets, as many as the row has room for (it fades the rest).
    private var toolsSummary: String? {
        model.toolsets.map { sets in
            let names = sets.filter(\.enabled).map(\.name)
            return names.isEmpty ? "none" : names.joined(separator: " · ")
        }
    }

    @ViewBuilder private var reasoningRow: some View {
        if let level = model.reasoning {
            Menu {
                ForEach(model.reasoningLevels, id: \.self) { effort in
                    Button { Task { await model.setReasoning(effort) } } label: {
                        if effort == level { Label(effort.title, systemImage: "checkmark") } else { Text(effort.title) }
                    }
                }
            } label: {
                HStack(spacing: Theme.Spacing.s) {
                    Text("Reasoning").foregroundStyle(Theme.ink)
                    Spacer(minLength: Theme.Spacing.s)
                    Text(level.title).font(.subheadline).foregroundStyle(Theme.ink2)
                    chevron
                }
                .contentShape(Rectangle())
            }
            .tint(Theme.ink)
            .accessibilityIdentifier("agent.reasoning")
        } else {
            LabeledContent("Reasoning") {
                if model.hasLoaded { Text("—").foregroundStyle(Theme.ink2) } else { Text("Medium").redacted(reason: .placeholder) }
            }
        }
    }

    // MARK: Memory

    private var memorySection: some View {
        Section {
            NavigationLink(value: MemoryRoute(name: model.name)) {
                VStack(spacing: Theme.Spacing.m) {
                    ForEach(MemoryFile.allCases) { file in
                        let usage = memory?.usage(of: file) ?? MemoryUsage(used: 0, limit: file.defaultCharacterLimit)
                        VStack(spacing: Theme.Spacing.xs + 2) {
                            HStack {
                                Text(file.title)
                                Spacer()
                                Text("\(usage.used.formatted()) / \(usage.limit.formatted())").graphiteMeta(.caption)
                            }
                            Capsule().fill(Theme.fill).frame(height: 6)
                                .overlay(alignment: .leading) {
                                    GeometryReader { proxy in
                                        Capsule().fill(Theme.ink).frame(width: proxy.size.width * usage.fraction)
                                    }
                                }
                        }
                    }
                }
                .padding(.vertical, Theme.Spacing.xs)
            }
            .accessibilityIdentifier("agent.memory")
        } header: {
            GraphiteHeader("Memory")
        }
        .graphiteCard()
    }

}

extension AgentPageView {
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
        } header: {
            GraphiteHeader("Look")
        }
        .graphiteCard()
    }

    private var inBotsSection: some View {
        Section {
            Toggle("Pinned", isOn: Binding(get: { model.isPinned }, set: { value in Task { await model.setPinned(value) } }))
                .graphiteListToggle()
                .accessibilityIdentifier("agent.pinned")
            Toggle("Hidden", isOn: Binding(get: { model.isHidden }, set: { value in Task { await model.setHidden(value) } }))
                .graphiteListToggle()
                .accessibilityIdentifier("agent.hidden")
            sectionMenu
        } header: {
            GraphiteHeader("In Bots")
        } footer: {
            Text("Hidden agents leave the Bots tab but stay here.")
        }
        .graphiteCard()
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
                .foregroundStyle(Theme.ink2)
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
        .graphiteCard()
    }

    private var deleteSection: some View {
        Section {
            Button("Delete Agent", role: .destructive) { model.requestDelete() }
                .frame(maxWidth: .infinity)
                .disabled(model.isDeleting)
                .accessibilityIdentifier("agent.delete")
        }
        .graphiteCard()
    }

    // MARK: Helpers

    private func syncDrafts() {
        if focus != .title { titleDraft = model.bot?.meta?.title ?? "" }
        if focus != .description { descriptionDraft = model.agentDescription }
        if focus != .emoji { emojiDraft = model.emoji ?? "" }
    }

    private func choosePhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        do {
            guard let photo = await AvatarImageEncoder.encode(from: try await AttachmentLoader.load(item).data) else {
                model.toast = .error("Couldn't read that photo.")
                return
            }
            await model.setPhoto(photo.data, mimeType: photo.mimeType)
        } catch {
            model.toast = .error(error.localizedDescription)
        }
    }

    /// A value row: the value, a placeholder while the first load is out, "—" when the server had none.
    private func row(_ title: String, _ value: String?, placeholder: String) -> some View {
        LabeledContent(title) { self.value(value, placeholder: placeholder) }
    }

    @ViewBuilder private func value(_ text: String?, placeholder: String) -> some View {
        if let text {
            Text(text).graphiteMeta()
        } else if model.hasLoaded {
            Text("—").foregroundStyle(Theme.ink2)
        } else {
            Text(placeholder).graphiteMeta().redacted(reason: .placeholder)
        }
    }
}
