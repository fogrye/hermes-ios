import HermesCore
import HermesMedia
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The glass composer at the bottom of a chat: attachments, growing text field, and one primary action.
struct ComposerView: View {
    @Bindable var model: ComposerViewModel
    let controls: ChatControlState
    let actions: ComposerActions
    /// The chat's project and branch (a pill beside the model pill) and "Files in <project>" in the "+" menu; `nil` for a
    /// composer that has no workspace.
    var workspace: ComposerWorkspace?
    /// An approval or clarify card is waiting in the transcript. On a phone on its side the keyboard leaves it no room, so
    /// the keyboard goes when one arrives (the field is one tap away).
    var requestWaiting = false

    /// Whether the text view has the keyboard; the field reports the user's own focus changes back through it.
    @State private var isFocused = false
    @State private var showsPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showsCamera = false
    @State private var showsModelPicker = false
    @State private var showsFileImporter = false
    @Environment(\.openURL) private var openURL
    @AppStorage(ReturnKeyMode.storageKey) private var returnKey = ReturnKeyMode.default
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The suggestion the arrow keys are on (hardware keyboard); Tab and Return take it.
    @State private var highlightedSuggestion: ComposerSuggestion.ID?
    @State private var fieldBlockHeight: CGFloat = 0
    @Environment(\.composerRoom) private var room

    private static let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            if let notice = model.notice {
                NoticeBar(
                    text: notice.message, isInfo: notice.isInfo, offersSettings: notice.offersSettings,
                    onSettings: openSettings, onDismiss: { model.notice = nil }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error = model.attachmentError {
                NoticeBar(text: error, isInfo: false, offersSettings: false, onSettings: {}, onDismiss: { model.attachmentError = nil })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let message = model.modelControls?.message {
                NoticeBar(
                    text: message.text, isInfo: message.isInfo, offersSettings: false, onSettings: {},
                    onDismiss: { model.modelControls?.message = nil }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if controls.side.runningCount > 0 {
                SideTaskStrip(tasks: controls.side.running, onStopWaiting: actions.dismissSide)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !controls.queue.isEmpty {
                QueueStrip(controls: controls, isTurnRunning: model.isTurnRunning, actions: actions)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let edit = controls.editing {
                EditingBanner(target: edit, onCancel: actions.cancelEdit)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let suggestions = model.suggestions, suggestions.isVisible, model.dictationState == .idle {
                SuggestionList(
                    items: suggestions.items, highlighted: highlightedSuggestion,
                    room: room.map { $0 - fieldBlockHeight - Theme.Spacing.s - Theme.Spacing.xs }, onPick: accept
                )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            VStack(spacing: Theme.Spacing.s) {
                if showsPills {
                    HStack(spacing: Theme.Spacing.xs) {
                        if let workspace, workspace.isVisible { WorkspacePill(workspace: workspace) }
                        if let modelControls = model.modelControls {
                            ModelPills(controls: modelControls, onOpenPicker: { showsModelPicker = true })
                        } else {
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.xs)
                }
                if !model.attachments.isEmpty || model.loadingAttachmentCount > 0 {
                    AttachmentStrip(
                        attachments: model.attachments, loadingCount: model.loadingAttachmentCount,
                        onRemove: { model.removeAttachment(id: $0) }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                inputRow
            }
            .padding(Theme.Spacing.s)
            .glassEffect(.regular, in: Self.shape)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldBlockHeight = $0 }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.bottom, Theme.Spacing.xs)
        .animation(.smooth(duration: 0.25), value: model.attachments.map(\.id))
        .animation(.smooth(duration: 0.25), value: model.loadingAttachmentCount)
        .animation(.smooth(duration: 0.25), value: model.modelControls?.message)
        .animation(.smooth(duration: 0.25), value: controls.queue.map(\.id))
        .animation(.smooth(duration: 0.25), value: controls.side.running.map(\.id))
        .animation(.smooth(duration: 0.25), value: controls.editing != nil)
        .animation(.smooth(duration: 0.25), value: showsQueueButton)
        .animation(.smooth(duration: 0.25), value: showsPills)
        .animation(.smooth(duration: 0.2), value: model.suggestions?.items.count ?? 0)
        .onChange(of: model.modelPickerRequests) { showsModelPicker = true }
        .onChange(of: model.suggestions?.items.map(\.id) ?? []) { _, ids in
            if let highlightedSuggestion, !ids.contains(highlightedSuggestion) { self.highlightedSuggestion = nil }
        }
        .sheet(isPresented: $showsModelPicker) {
            if let controls = model.modelControls {
                ModelPickerSheet(
                    mode: .chat, catalog: controls.catalog, profile: controls.profile, current: controls.current,
                    isTurnRunning: model.isTurnRunning, controls: controls,
                    filter: controls.filter,
                    onPick: { selection in Task { await controls.pick(selection) } }
                )
            }
        }
        .alert(
            "Use this model?",
            isPresented: Binding(
                get: { model.modelControls?.confirmation != nil },
                set: { if !$0 { model.modelControls?.confirmation = nil } }
            ),
            presenting: model.modelControls?.confirmation
        ) { _ in
            Button("Use model") { Task { await model.modelControls?.confirmPendingModel() } }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
        .animation(.smooth(duration: 0.25), value: model.notice)
        .animation(.smooth(duration: 0.25), value: model.attachmentError)
        .animation(.smooth(duration: 0.25), value: model.dictationState)
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            for url in urls { model.attach { try AttachmentLoader.load(fileURL: url) } }
        }
        .sheet(isPresented: $showsCamera) {
            CameraPicker { image in
                showsCamera = false
                model.attach {
                    guard let attachment = AttachmentLoader.load(image: image) else { throw CameraAttachmentError() }
                    return attachment
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            for item in items { model.attach { try await AttachmentLoader.load(item) } }
            photoItems = []
        }
        .onChange(of: model.insertionCount) { isFocused = true }
        .onChange(of: requestWaiting) { _, waiting in
            if waiting && verticalSizeClass == .compact { isFocused = false }
        }
        .onChange(of: model.recorderIsActive) { _, active in
            if !active { model.recorderStopped() }
        }
    }

    // MARK: Input row

    /// A turn runs (and no edit is under way): the extra "Add to queue" button shows next to Send.
    private var showsQueueButton: Bool { model.isTurnRunning && controls.editing == nil }

    /// The model and workspace pills sit above the field, except while a phone on its side has the keyboard up: the keyboard
    /// takes more than half of the screen there, and what is left is for the field (and a suggestion list) and the transcript.
    private var showsPills: Bool {
        guard model.dictationState == .idle, model.modelControls != nil || workspace?.isVisible == true else { return false }
        return !(verticalSizeClass == .compact && isFocused)
    }

    @ViewBuilder
    private var inputRow: some View {
        switch model.dictationState {
        case .idle:
            HStack(alignment: .bottom, spacing: Theme.Spacing.s) {
                attachMenu
                DraftField(model: model, isFocused: $isFocused, onKey: handleKey)
                if showsQueueButton { queueButton }
                primaryButton
            }
            .transition(.opacity)
        case .recording:
            RecordingBar(model: model).transition(.opacity.combined(with: .scale(scale: 0.96)))
        case .transcribing:
            TranscribingBar(onCancel: model.cancelDictation).transition(.opacity)
        }
    }

    private var attachMenu: some View {
        Menu {
            // Attachments first (they are what "+" is for; a menu this low opens upward, so the first item is the one under
            // the thumb), then the project's files, which put a reference into the message instead of attaching anything.
            Button("Photo Library", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
            if CameraPicker.isAvailable {
                Button("Camera", systemImage: "camera") { showsCamera = true }
            }
            Button("Choose File", systemImage: "doc") { showsFileImporter = true }
            if let workspace, let browse = workspace.browse, let title = workspace.browseTitle {
                Divider()
                Button(title, systemImage: "folder.badge.gearshape", action: browse)
                    .accessibilityIdentifier("composer.attach.project")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .background(.quaternary, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Attach")
        .accessibilityIdentifier("composer.attach")
        .frame(height: 44)
    }

    // MARK: Primary action

    private var primaryButton: some View {
        let action = model.primaryAction
        return Button {
            switch action {
            case .send: actions.send()
            case .stop: actions.stop()
            case .dictate: model.startDictation()
            }
        } label: {
            primaryGlyph(action)
        }
        .buttonStyle(.plain)
        .disabled(action == .send && !model.isSendEnabled)
        .animation(.smooth(duration: 0.2), value: action)
        .accessibilityLabel(Self.label(for: action))
        .accessibilityIdentifier(Self.identifier(for: action))
        .frame(height: 44)
    }

    /// While a turn runs, next to Send: always puts the message in the queue (Send follows the preference in Settings).
    private var queueButton: some View {
        Button(action: actions.queue) {
            Image(systemName: "text.line.last.and.arrowtriangle.forward")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(.quaternary, in: Circle())
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canQueue)
        .opacity(model.canQueue ? 1 : 0.4)
        .animation(.smooth(duration: 0.2), value: model.canQueue)
        .accessibilityLabel("Add to queue")
        .accessibilityIdentifier("composer.addToQueue")
        .frame(height: 44)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    private func primaryGlyph(_ action: ComposerViewModel.PrimaryAction) -> some View {
        Image(systemName: Self.symbol(for: action))
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Self.glyphColor(for: action))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 36, height: 36)
            .background(background(for: action), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    // MARK: Suggestions

    /// Writes the suggestion into the draft (which asks for the next suggestions) and keeps typing in the field.
    private func accept(_ suggestion: ComposerSuggestion) {
        guard let suggestions = model.suggestions else { return }
        model.draft = suggestions.accepted(suggestion, in: model.draft)
        isFocused = true
    }

    // MARK: Hardware keys

    /// A hardware key in the field: `ComposerKeyRouter` decides, this applies the answer. False leaves the key to the text
    /// view (Shift-Return's new line, Up and Down inside text); the on-screen keyboard never gets here.
    private func handleKey(_ key: ComposerKey, _ modifiers: EventModifiers) -> Bool {
        let items = model.suggestions?.items ?? []
        let context = ComposerKeyContext(
            mode: returnKey,
            canSend: model.isSendEnabled,
            draftIsEmpty: !model.hasDraftText,
            hasAttachments: !model.attachments.isEmpty || model.loadingAttachmentCount > 0,
            isEditing: controls.editing != nil,
            suggestionCount: model.dictationState == .idle ? items.count : 0,
            highlighted: items.firstIndex { $0.id == highlightedSuggestion },
            lastSent: actions.lastSentText
        )
        switch ComposerKeyRouter.action(for: key, modifiers: modifiers, context: context) {
        case .system:
            return false
        case .swallow:
            break
        case .send:
            actions.send()
        case let .acceptSuggestion(index):
            accept(items[index])
        case let .moveHighlight(move):
            let current = items.firstIndex { $0.id == highlightedSuggestion }
            highlightedSuggestion = SuggestionCursor.moved(move, from: current, count: items.count).map { items[$0].id }
        case .dismissSuggestions:
            model.suggestions?.dismiss(draft: model.draft)
        case let .recall(text):
            model.draft = text
        case .cancelEdit:
            actions.cancelEdit()
        }
        return true
    }

    private func background(for action: ComposerViewModel.PrimaryAction) -> AnyShapeStyle {
        switch action {
        case .send:
            AnyShapeStyle(Color.accentColor.opacity(model.isSendEnabled ? 1 : 0.4))
        case .stop:
            AnyShapeStyle(Color.primary)
        case .dictate:
            AnyShapeStyle(.quaternary)
        }
    }

    /// Dark glyphs on the amber send button (white on amber is about 2.8:1, under the 3:1 a graphic needs); the stop
    /// button inverts with the appearance so the glyph never vanishes into its fill.
    private static func glyphColor(for action: ComposerViewModel.PrimaryAction) -> Color {
        switch action {
        case .send: Color.black.opacity(0.85)
        case .stop: Color(.systemBackground)
        case .dictate: Color.primary
        }
    }

    nonisolated static func symbol(for action: ComposerViewModel.PrimaryAction) -> String {
        switch action {
        case .send: "arrow.up"
        case .stop: "stop.fill"
        case .dictate: "waveform"
        }
    }

    nonisolated static func label(for action: ComposerViewModel.PrimaryAction) -> String {
        switch action {
        case .send: "Send"
        case .stop: "Stop"
        case .dictate: "Dictate"
        }
    }

    nonisolated static func identifier(for action: ComposerViewModel.PrimaryAction) -> String {
        switch action {
        case .send: "composer.send"
        case .stop: "composer.stop"
        case .dictate: "composer.dictate"
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

/// The camera returned an image that could not be turned into an attachment.
private struct CameraAttachmentError: LocalizedError {
    var errorDescription: String? { "Couldn't use that photo." }
}

/// Dismissible message above the composer (dictation / attachment problems and heads-ups).
private struct NoticeBar: View {
    let text: String
    let isInfo: Bool
    let offersSettings: Bool
    let onSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: isInfo ? "info.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(isInfo ? Color.secondary : Color.orange)
            Text(text).font(.footnote)
            Spacer(minLength: Theme.Spacing.xs)
            if offersSettings {
                Button("Open Settings", action: onSettings)
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("composer.notice.settings")
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s + 2)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.notice")
    }
}
