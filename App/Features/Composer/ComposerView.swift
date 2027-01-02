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
    /// the keyboard goes when one arrives (the field is one tap away), and the composer shrinks to its field row (no pills,
    /// the queue as a badge) so the card, which has to be answered, stands whole above it.
    var requestWaiting = false

    /// Whether the text view has the keyboard; the field reports the user's own focus changes back through it.
    @State private var isFocused = false
    /// The bar that was up last (see `barKind`).
    @State private var lastBar = BarKind.voice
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
    /// The height of the field part of the glass block, without the suggestion list (for that list's room). A holder: the block's height moves with
    /// every line the field grows by, and only an open suggestion list needs it.
    @State private var fieldBlock = MeasuredHeight()
    /// The queue's popover, which stands in for its strip while a phone on its side has the keyboard up.
    @State private var showsQueue = false
    @Environment(\.composerRoom) private var room
    /// When the fingers of the primary button's taps went down (see `ComposerViewModel.registerPrimaryTap`).
    @State private var touches = TouchClock()
    @Namespace private var glassNamespace

    private static let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    var body: some View {
        // The queue strip and the composer share one container so the strip morphs out of / into the composer's glass.
        GlassEffectContainer(spacing: Theme.Spacing.m) { stack }
    }

    private var stack: some View {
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
            if controls.side.runningCount > 0 {
                SideTaskStrip(tasks: controls.side.running, onStopWaiting: actions.dismissSide)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !controls.queue.isEmpty, !collapsesQueue {
                QueueStrip(controls: controls, isTurnRunning: model.isTurnRunning, actions: actions, glassNamespace: glassNamespace)
                    .transition(.opacity)
            }
            if let edit = controls.editing {
                EditingBanner(target: edit, onCancel: actions.cancelEdit)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // The suggestions grow upward from the field and share its glass.
            VStack(spacing: Theme.Spacing.s) {
                if let suggestions = model.suggestions, suggestions.isVisible, !isBarActive {
                    VStack(spacing: 0) {
                        MeasuredSuggestionList(
                            items: suggestions.items, highlighted: highlightedSuggestion, screen: room, fieldBlock: fieldBlock,
                            onPick: accept
                        )
                        Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.horizontal, Theme.Spacing.xs)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                VStack(spacing: Theme.Spacing.s) {
                    if !model.attachments.isEmpty || model.loadingAttachmentCount > 0 {
                        AttachmentStrip(
                            attachments: model.attachments, loadingCount: model.loadingAttachmentCount,
                            onRemove: { model.removeAttachment(id: $0) }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    inputRow
                }
                // Measured without the list: the list's room is what is left around the field.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldBlock.value = $0 }
            }
            .padding(.horizontal, isCompact ? Theme.Spacing.xs + 2 : Theme.Spacing.s)
            .padding(.vertical, isCompact ? Theme.Spacing.xxs : Theme.Spacing.s)
            .glassEffect(.regular, in: Self.shape)
            .glassEffectID("composer.field", in: glassNamespace)
        }
        // Over the transcript, not a row of the stack: it comes and goes by itself and must move nothing.
        .overlay(alignment: .top) { ModelMessageBar(controls: model.modelControls) }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.bottom, isCompact ? 0 : Theme.Spacing.xs)
        .animation(.smooth(duration: 0.25), value: model.attachments.map(\.id))
        .animation(.smooth(duration: 0.25), value: model.loadingAttachmentCount)
        .animation(.smooth(duration: 0.25), value: controls.queue.map(\.id))
        .animation(.smooth(duration: 0.25), value: controls.side.running.map(\.id))
        .animation(.smooth(duration: 0.25), value: controls.editing != nil)
        .animation(.smooth(duration: 0.25), value: showsStopSlot)
        .animation(.smooth(duration: 0.25), value: showsPills)
        .animation(.smooth(duration: 0.25), value: model.voice?.isActive)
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
            isPresented: confirmationShown,
            presenting: model.modelControls?.confirmation
        ) { confirmation in
            Button("Use model") { Task { await model.modelControls?.confirmPendingModel(confirmation) } }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
        .animation(.smooth(duration: 0.25), value: model.notice)
        .animation(.smooth(duration: 0.25), value: model.attachmentError)
        .onChange(of: model.notice) { _, notice in
            if notice != nil, isVoiceActive { model.haptics.warning() }
        }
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
        .modifier(
            FocusSync(
                model: model, isFocused: isFocused, collapsesQueue: collapsesQueue, queueIsEmpty: controls.queue.isEmpty,
                showsQueue: $showsQueue
            )
        )
        .onChange(of: requestWaiting) { _, waiting in
            if waiting && verticalSizeClass == .compact { isFocused = false }
        }
        .onChange(of: model.recorderIsActive) { _, active in
            if !active { model.recorderStopped() }
        }
    }

    private var confirmationShown: Binding<Bool> {
        Binding(
            get: { model.modelControls?.confirmation != nil },
            set: { if !$0 { model.modelControls?.confirmation = nil } }
        )
    }

    // MARK: Input row

    /// A turn runs (and no edit is under way): the Stop slot shows left of the primary button. Stop with a draft in the
    /// field, an empty slot (so the trailing controls keep one width) otherwise.
    private var showsStopSlot: Bool { model.isTurnRunning && controls.editing == nil }

    private var isCompact: Bool { verticalSizeClass == .compact }

    /// The height of a control in the input row and its round glyph: a phone on its side with the keyboard up has
    /// the room for the field, not for 44 pt buttons (the field itself is 38 pt tall).
    private var controlHeight: CGFloat { isCompact ? 38 : 44 }
    private var circleSize: CGFloat { isCompact ? 32 : 34 }
    /// The primary button is the board's 38 pt circle (34 on its side).
    private var primarySize: CGFloat { circleSize + 4 }

    /// A phone on its side that has little height for the transcript: the keyboard is up, or a card waits for its answer.
    private var isTight: Bool { isCompact && (isFocused || requestWaiting) }

    /// The queue strip is a row of its own above the field. When the height is tight (see `isTight`) there is no row to
    /// spare (the queue would take a third of what the transcript has left), so the queue becomes a badge beside the field
    /// and its list a popover.
    private var collapsesQueue: Bool { isTight }

    /// The model and workspace pills sit in the controls row under the field (on its side, in the field's one row), except
    /// while a card waits for its answer on a phone on its side: the card needs the room more than the pills do.
    private var showsPills: Bool {
        // The pills stay as they are while a bar (voice, dictation) stands in for the row: the hidden row keeps its layout, so
        // the swap back does not move the field.
        guard model.modelControls != nil || workspace?.isVisible == true else { return false }
        // On its side the pills share the one row with the field (the board's landscape composer shows the model pill).
        return !(isCompact && requestWaiting)
    }

    /// A voice conversation runs in this chat: the voice bar stands in for the field row.
    private var isVoiceActive: Bool { model.voice?.isActive == true }

    /// A voice note is being recorded or turned into text: the dictation bar stands in for the field row.
    private var isDictationActive: Bool { model.dictationState != .idle }

    private var isBarActive: Bool { isVoiceActive || isDictationActive }

    private enum BarKind { case voice, dictation }

    /// Which bar is up; while the bar fades out (nothing is active any more) the one that was.
    private var barKind: BarKind { isVoiceActive ? .voice : isDictationActive ? .dictation : lastBar }

    /// The waveform button shows whether or not text is typed (so the field's width never depends on the draft), except
    /// while a turn runs (Stop's slot is there) or an edit is under way.
    private var showsVoiceButton: Bool {
        !showsStopSlot && controls.editing == nil && model.voice?.isAvailable == true
    }

    @ViewBuilder
    private var inputRow: some View {
        // A bar swaps with the field row in one motion (see `BarSwapRow`): the glass, the content and (through the chat's
        // insets) the transcript move together. The field row stays laid out under it, so nothing in it moves meanwhile.
        BarSwapRow(isActive: isBarActive) {
            VStack(spacing: 0) { fieldRow }
        } bar: {
            switch barKind {
            case .voice:
                if let voice = model.voice {
                    VoiceBar(voice: voice, haptics: model.haptics)
                }
            case .dictation:
                DictationBar(model: model)
            }
        }
        // The keyboard goes with the field it belonged to (the bar has none).
        .onChange(of: isBarActive) { _, active in
            if active { isFocused = false }
        }
        .onChange(of: isVoiceActive) { _, active in
            if active { lastBar = .voice }
        }
        .onChange(of: isDictationActive) { _, active in
            if active { lastBar = .dictation }
        }
    }

    private var fieldRow: some View {
        ComposerLayout(isTight: isCompact, showsPills: showsPills, controlsHeight: circleSize, spacing: Theme.Spacing.s) {
            attachMenu
            DraftField(model: model, isFocused: $isFocused, onKey: handleKey)
                .padding(.horizontal, isCompact ? 0 : Theme.Spacing.xs)
            ComposerPillsRow(
                workspace: workspace, modelControls: model.modelControls, height: circleSize,
                onOpenPicker: { showsModelPicker = true }
            )
            .opacity(showsPills ? 1 : 0)
            .allowsHitTesting(showsPills)
            .accessibilityHidden(!showsPills)
            HStack(spacing: Theme.Spacing.s) {
                if collapsesQueue, !controls.queue.isEmpty { queueBadge }
                if showsStopSlot { stopSlot }
                if showsVoiceButton { voiceButton }
                primaryButton
            }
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
                .foregroundStyle(Theme.ink)
                .frame(width: circleSize, height: circleSize)
                .background(Theme.fill, in: Circle())
                .frame(width: controlHeight, height: controlHeight)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Attach")
        .accessibilityIdentifier("composer.attach")
        .frame(height: controlHeight)
    }

    private var voiceButton: some View {
        Button {
            guard !tapIsBurst() else { return }
            model.haptics.recordStart()
            model.voice?.start()
        } label: {
            Image(systemName: "waveform")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: circleSize, height: circleSize)
                .background(Theme.fill, in: Circle())
                .frame(width: controlHeight, height: controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voice Mode")
        .accessibilityIdentifier("composer.voice")
        .frame(height: controlHeight)
    }

    // MARK: Primary action

    private var primaryButton: some View {
        let action = model.primaryAction
        return Menu {
            // While a turn runs, a long press on Send offers what Send follows the setting for: always queue the message.
            if showsStopSlot, action == .send {
                Button("Add to Queue", systemImage: "text.badge.plus", action: actions.queue)
                    .disabled(!model.canQueue)
                    .accessibilityIdentifier("composer.addToQueue")
            }
        } label: {
            primaryGlyph(action)
        } primaryAction: {
            let isBurst = tapIsBurst()
            switch action {
            case .send:
                actions.send()
            case .stop:
                if !isBurst { actions.stop() }
            case .dictate:
                if !isBurst { model.startDictation() }
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .background { TouchClockObserver(clock: touches) }
        .disabled(action == .send && !model.isSendEnabled)
        .animation(.smooth(duration: 0.2), value: action)
        .accessibilityLabel(Self.label(for: action))
        .accessibilityIdentifier(Self.identifier(for: action))
        .accessibilityActions {
            if showsStopSlot, action == .send, model.canQueue {
                Button("Add to Queue", action: actions.queue)
            }
        }
        .frame(height: controlHeight)
    }

    /// Registers a tap on the primary button or the waveform beside it, taken at the moment its finger went down (see
    /// `ComposerViewModel.registerPrimaryTap`); true when it is the tail of a burst.
    private func tapIsBurst() -> Bool {
        let handled = ProcessInfo.processInfo.systemUptime
        let touched = touches.touchTime(handledAt: handled)
        return model.registerPrimaryTap(at: touched)
    }

    /// While a phone on its side has the keyboard up: the count of queued messages; a tap lists them (Send now / Edit /
    /// Delete), as the strip does.
    private var queueBadge: some View {
        Button { showsQueue.toggle() } label: {
            Label("\(controls.queue.count)", systemImage: "clock")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, Theme.Spacing.s)
                .frame(height: circleSize)
                .background(Theme.fill, in: Capsule())
                .frame(minWidth: controlHeight, minHeight: controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(controls.isQueuePaused ? "\(controls.queue.count) Queued — paused" : "\(controls.queue.count) Queued")
        .accessibilityIdentifier("composer.queue.badge")
        .frame(height: controlHeight)
        .popover(isPresented: $showsQueue) {
            QueueStrip(controls: controls, isTurnRunning: model.isTurnRunning, actions: actions, listsAll: true)
                .frame(minWidth: 300, maxWidth: 420)
                .padding(Theme.Spacing.s)
                .presentationCompactAdaptation(.popover)
        }
    }

    /// While a turn runs, left of the primary button: Stop stays reachable with a draft in the field (the primary button is
    /// Send then). With an empty field Stop is the primary button, and this slot keeps its width empty, so the field and the
    /// pills never change width when the first character is typed.
    @ViewBuilder
    private var stopSlot: some View {
        if model.primaryAction == .stop {
            Color.clear
                .frame(width: controlHeight, height: controlHeight)
                .accessibilityHidden(true)
        } else {
            Button(action: actions.stop) {
                Image(systemName: Self.symbol(for: .stop))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: circleSize, height: circleSize)
                    .background(Theme.fill, in: Circle())
                    .frame(width: controlHeight, height: controlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Self.label(for: .stop))
            .accessibilityIdentifier(Self.identifier(for: .stop))
            .frame(height: controlHeight)
        }
    }

    private func primaryGlyph(_ action: ComposerViewModel.PrimaryAction) -> some View {
        Image(systemName: Self.symbol(for: action))
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Self.glyphColor(for: action))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: primarySize, height: primarySize)
            .background(background(for: action), in: Circle())
            .frame(width: controlHeight, height: controlHeight)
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
            AnyShapeStyle(Theme.signal.opacity(model.isSendEnabled ? 1 : 0.4))
        case .stop:
            AnyShapeStyle(Theme.ink)
        case .dictate:
            AnyShapeStyle(Theme.ink)
        }
    }

    /// Dark glyphs on the amber send button (white on amber is about 2.8:1, under the 3:1 a graphic needs); the stop
    /// button inverts with the appearance so the glyph never vanishes into its fill.
    private static func glyphColor(for action: ComposerViewModel.PrimaryAction) -> Color {
        switch action {
        case .send: Color.black.opacity(0.88)
        case .stop: Theme.ground
        case .dictate: Theme.ground
        }
    }

    nonisolated static func symbol(for action: ComposerViewModel.PrimaryAction) -> String {
        switch action {
        case .send: "arrow.up"
        case .stop: "stop.fill"
        case .dictate: "mic"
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

/// What follows the field's focus: the model's mirror of it (the chat's chrome reads that), and the queue's popover, which
/// closes when its badge goes (the keyboard left, the queue emptied).
private struct FocusSync: ViewModifier {
    let model: ComposerViewModel
    let isFocused: Bool
    let collapsesQueue: Bool
    let queueIsEmpty: Bool
    @Binding var showsQueue: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: isFocused) { _, focused in model.isFieldFocused = focused }
            .onChange(of: collapsesQueue) { _, collapsed in if !collapsed { showsQueue = false } }
            .onChange(of: queueIsEmpty) { _, empty in if empty { showsQueue = false } }
    }
}

/// The camera returned an image that could not be turned into an attachment.
private struct CameraAttachmentError: LocalizedError {
    var errorDescription: String? { "Couldn't use that photo." }
}

/// What the model controls have to say, standing just above the composer.
private struct ModelMessageBar: View {
    let controls: ModelControls?

    var body: some View {
        ZStack {
            if let message = controls?.message {
                NoticeBar(
                    text: message.text, isInfo: message.isInfo, offersSettings: false, onSettings: {},
                    onDismiss: { controls?.message = nil }
                )
                .transition(.opacity)
            }
        }
        // The overlay is proposed the composer's height: a long failure takes the height it needs.
        .fixedSize(horizontal: false, vertical: true)
        .alignmentGuide(.top) { $0[.bottom] + Theme.Spacing.s }
        .animation(.smooth(duration: 0.25), value: controls?.message)
    }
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
                .foregroundStyle(isInfo ? Theme.ink2 : Color.red)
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
