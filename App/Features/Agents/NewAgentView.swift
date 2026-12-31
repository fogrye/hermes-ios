import HermesCore
import HermesMedia
import PhotosUI
import SwiftUI

/// The New Agent sheet (also "Duplicate", started from another agent).
struct NewAgentView: View {
    @Bindable var model: NewAgentViewModel
    /// Called with the created agent; the caller closes the sheet and opens its Bot Chat.
    let onCreated: (BotProfile, _ notice: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var photoItem: PhotosPickerItem?
    @State private var previewImage: UIImage?
    @State private var isPickingModel = false
    @State private var showsAdvanced = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var focus: Field?

    private enum Field: Hashable { case title, handle, details, instructions, emoji }

    var body: some View {
        NavigationStack {
            Form {
                // A phone on its side has room for little more than a field above the keyboard: the name comes first there
                // (the avatar card is a scroll away), and in portrait the card leads as before. Either way the name has the
                // keyboard when the sheet opens.
                if Self.leadsWithIdentity(verticalSizeClass: verticalSizeClass) {
                    identitySection
                    lookSection
                } else {
                    lookSection
                    identitySection
                }
                advancedSection
                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("newAgent.error")
                    }
                    .graphiteCard()
                }
            }
            .graphiteForm()
            .navigationTitle(model.cloneFrom == nil ? "New Agent" : "Duplicate Agent")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .task {
                // The sheet is still sliding in when this starts: a focus asked for before the field is on screen is dropped.
                try? await Task.sleep(for: .milliseconds(400))
                if focus == nil { focus = .title }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.isCreating)
                        .accessibilityIdentifier("newAgent.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isCreating {
                        ProgressView()
                    } else {
                        // The ink capsule of the sheet-button rule; its label stays readable while Create is disabled.
                        Button { Task { await create() } } label: {
                            Text("Create").font(.body.weight(.semibold)).foregroundStyle(model.canCreate ? Theme.ground : Theme.ink3)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.ink)
                        .disabled(!model.canCreate)
                            .accessibilityIdentifier("newAgent.create")
                    }
                }
            }
            .interactiveDismissDisabled(model.isCreating)
            .task(id: photoItem) {
                guard let item = photoItem else { return }
                defer { photoItem = nil }
                do {
                    guard let photo = await AvatarImageEncoder.encode(from: try await AttachmentLoader.load(item).data) else {
                        model.errorMessage = "Couldn't read that photo."
                        return
                    }
                    model.photo = photo.data
                    model.photoMimeType = photo.mimeType
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
            .task(id: model.photo) {
                previewImage = if let photo = model.photo { await AvatarThumbnail.make(from: photo) } else { nil }
            }
            .sheet(isPresented: $isPickingModel) {
                ModelPickerSheet(
                    mode: .defaultModel, catalog: model.catalog, profile: nil,
                    current: CurrentModel(provider: model.model?.provider, model: model.model?.model), filter: model.filter,
                    onPick: { model.model = $0 }
                )
            }
        }
        .accessibilityIdentifier("newAgent.sheet")
    }

    private func create() async {
        focus = nil
        if let agent = await model.create() { onCreated(agent, model.notice) }
    }

    /// Compact height: the name field is the first row, so it is on screen (and can take focus) in the sheet's first frame.
    nonisolated static func leadsWithIdentity(verticalSizeClass: UserInterfaceSizeClass?) -> Bool {
        verticalSizeClass == .compact
    }

    // MARK: Sections

    private var lookSection: some View {
        Section {
            VStack(spacing: Theme.Spacing.m) {
                VStack(spacing: Theme.Spacing.xs) {
                    preview
                        .padding(.bottom, Theme.Spacing.xs)
                    Text(model.title.nonEmpty ?? model.name.nonEmpty ?? "New agent")
                        .font(.system(.headline, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .fadeTruncation()
                        .lineLimit(1)
                    Text("@" + (model.handle.nonEmpty ?? "handle")).font(Font.meta(.caption)).foregroundStyle(Theme.ink2)
                }
                shapePicker
                swatches
                TextField("Emoji (optional)", text: $model.emoji)
                    .multilineTextAlignment(.center)
                    .focused($focus, equals: .emoji)
                    .onChange(of: model.emoji) { model.emoji = String(model.emoji.prefix(1)) }
                    .frame(maxWidth: 200)
                    .accessibilityIdentifier("newAgent.emoji")
                HStack(spacing: Theme.Spacing.l) {
                    let photoTitle = model.photo == nil ? "Choose Photo" : "Change Photo"
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(photoTitle, systemImage: "photo")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("newAgent.photo")
                    if model.photo != nil {
                        Button("Remove", role: .destructive) { model.photo = nil }
                            .buttonStyle(.borderless)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.xs)
        }
        .graphiteCard()
    }

    private var previewName: String { model.title.nonEmpty ?? model.name.nonEmpty ?? "?" }

    private var preview: some View {
        AvatarView(
            name: previewName, image: previewImage,
            color: model.colorHex.flatMap(Color.init(css:)), size: 84,
            shape: model.shape ?? AvatarShape.defaultShape(for: model.name), emoji: model.emoji.nonEmpty, seed: model.name,
            hasPhoto: model.photo != nil
        )
    }

    private var shapePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.m) {
                ForEach(AvatarShape.pickerShapes, id: \.wire) { shape in
                    let selected = (model.shape ?? AvatarShape.defaultShape(for: model.name)).sameFamily(as: shape)
                    Button {
                        model.shape = shape.isFace ? .face(seed: AvatarFaceSeed.random(), kind: nil) : shape
                    } label: {
                        AvatarView(
                            name: previewName, image: nil, color: model.colorHex.flatMap(Color.init(css:)), size: 34, shape: shape,
                            emoji: model.emoji.nonEmpty, seed: model.name
                        )
                        .overlay(AvatarOutline(shape: shape, seed: model.name).stroke(.primary, lineWidth: selected ? 2.5 : 0).padding(-4))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(shape.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("newAgent.shape.\(shape.isFace ? "face" : shape.wire)")
                }
            }
            .padding(.horizontal, Theme.Spacing.xs)
        }
    }

    private var swatches: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.m) {
                ForEach([nil] + AgentPalette.hexes.map(Optional.some), id: \.self) { hex in swatch(hex: hex) }
            }
            .padding(.horizontal, Theme.Spacing.xs)
        }
    }

    private func swatch(hex: String?) -> some View {
        let fill = hex.flatMap(Color.init(hex:)) ?? Color.avatarColor(for: model.title.nonEmpty ?? model.name)
        let selected = model.colorHex?.lowercased() == hex?.lowercased()
        return Button {
            model.colorHex = hex
        } label: {
            Circle()
                .fill(fill)
                .frame(width: 30, height: 30)
                .overlay {
                    if hex == nil { Image(systemName: "wand.and.stars").font(.caption).foregroundStyle(.white) }
                }
                .overlay(Circle().strokeBorder(.primary, lineWidth: selected ? 2.5 : 0).padding(-4))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hex == nil ? "Automatic color" : "Color \(hex ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("newAgent.color.\(hex ?? "auto")")
    }

    /// Handle, Name and "For" in one card, each with its 92 pt label (as the board lays them out).
    private var identitySection: some View {
        Section {
            HStack(spacing: 2) {
                fieldLabel("Handle")
                Text("@").font(Font.meta(.body)).foregroundStyle(Theme.ink3)
                TextField("handle", text: $model.handle)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(Font.meta(.body))
                    .focused($focus, equals: .handle)
                    .onChange(of: model.handle) { if focus == .handle { model.handleChanged() } }
                    .accessibilityIdentifier("newAgent.handle")
            }
            HStack {
                fieldLabel("Name")
                TextField("Optional", text: $model.title)
                    .focused($focus, equals: .title)
                    .onChange(of: model.title) { model.titleChanged() }
                    .accessibilityIdentifier("newAgent.title")
            }
            HStack(alignment: .top) {
                fieldLabel("For")
                TextField("What is it for?", text: $model.details, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focus, equals: .details)
                    .accessibilityIdentifier("newAgent.description")
            }
        } footer: {
            if let message = model.handleMessage {
                Text(message).foregroundStyle(.red).accessibilityIdentifier("newAgent.handleProblem")
            } else {
                Text("Lowercase letters, digits, - and _.")
            }
        }
        .graphiteCard()
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.ink2).frame(width: 92, alignment: .leading)
    }

    private var advancedSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showsAdvanced) {
                Picker("Start from", selection: $model.cloneFrom) {
                    Text("Fresh").tag(String?.none)
                    ForEach(model.sources) { bot in
                        Text(bot.isDefault ? "\(bot.title) (Default)" : bot.title).tag(String?.some(bot.name))
                    }
                }
                .accessibilityIdentifier("newAgent.startFrom")

                Button { isPickingModel = true } label: {
                    LabeledContent("Model") {
                        Text(model.model.map { ModelDisplayName.displayName($0.model) } ?? "Same as Hermes")
                            .graphiteMeta(.body)
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("newAgent.model")
                if model.model != nil {
                    Button("Use Hermes' model", role: .destructive) { model.model = nil }
                }

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Instructions").font(.subheadline).foregroundStyle(Theme.ink2)
                    TextField("How should it behave?", text: $model.instructions, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focus, equals: .instructions)
                        .accessibilityIdentifier("newAgent.instructions")
                }

                Toggle("Start without bundled skills", isOn: $model.withoutBundledSkills)
                    .graphiteListToggle()
                    .accessibilityIdentifier("newAgent.noSkills")
                Toggle("Copy API keys", isOn: $model.copyAPIKeys)
                    .graphiteListToggle()
                    .accessibilityIdentifier("newAgent.copyKeys")
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Advanced")
                    Text("start from · model · instructions · skills").font(Font.meta(.caption)).foregroundStyle(Theme.ink3)
                        .fadeTruncation().lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("newAgent.advanced")
            }
        }
        .graphiteCard()
    }
}
