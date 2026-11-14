import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// A conversation: the transcript (`ChatTranscriptView`), the composer in the bottom safe-area inset, the header menu.
struct ChatView: View {
    let model: ChatViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openChat) private var openChat
    @State private var toast: ToastMessage?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var showsContext = false
    /// Published to the menu commands; one object for the life of the screen (see `ChatKeyActions`).
    @State private var keys = ChatKeyActions()
    @State private var picker: WorkspacePickerKind?
    @State private var showsWorkspace = false
    @Environment(\.openFiles) private var openFiles
    @Environment(\.filesStore) private var filesStore
    /// The height between the navigation bar and the keyboard (or the bottom edge): what the composer may stack above its field.
    /// A holder, not a `@State` height: the keyboard moves it every frame and nothing but a suggestion list reads it.
    @State private var composerRoom = MeasuredHeight()

    var body: some View {
        // The environment (and the scene's focused values) is kept by UIKit trait caches long after the screen is gone:
        // what is put there must not capture this struct (the model, the `@State` that holds `keys`), only bindings.
        let toastBinding = $toast
        let linker = fileLinker
        return ChatTranscriptView(model: model)
            .environment(\.showToast, ShowToastAction { toastBinding.wrappedValue = $0 })
            .environment(\.markdownMedia, model.images.mediaProvider)
            .environment(\.markdownFiles, linker.markdown)
            .environment(\.chatFiles, linker)
            .environment(\.canvasResolver, model.canvasResolver)
            // A safe-area *bar*, not an inset: the system draws the scroll edge effect (the soft fade) under it; the
            // transcript's collection view sets its own edge effect styles.
            .safeAreaBar(edge: .bottom, spacing: 0) {
                BottomAnchoredLayout {
                    ComposerView(
                        model: model.composer, controls: model.controls, actions: composerActions, workspace: composerWorkspace,
                        requestWaiting: model.newestRequestRowID != nil
                    )
                    .environment(\.composerRoom, composerRoom)
                    .frame(maxWidth: Theme.Layout.columnWidth)
                    .frame(maxWidth: .infinity)
                }
            }
            // Measured outside the bar: inside it the composer's own height is already off the room, and the suggestion list
            // (part of the composer) would shrink the room it asks for. The height is already what the bars and the keyboard
            // leave (subtracting the safe-area insets again took the keyboard off twice).
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerRoom.value = $0 }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                model.appBecameActive()
                Task { await model.resyncRequests() }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    ForkBanner(model: model)
                    if let goal = model.controls.goal {
                        GoalPill(goal: goal) { model.controls.showsGoal = true }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            .animation(.smooth(duration: 0.25), value: model.controls.goal)
            .sheet(isPresented: Bindable(model.controls).showsGoal) { GoalSheet(model: model) }
            .artifactsSheet(Bindable(model.controls).artifacts, chat: model)
            .fileViewerSheet(Bindable(model.controls).fileViewer, chat: model)
            .navigationBarTitleDisplayMode(.inline)
            .hidesTabBar()
            .fitsTitleView()
            .hidesBarWhileTyping(reading: { model.composer.isFieldFocused })
            .navigationTitle(ChatPreview.friendly(model.title))
            .toolbar { toolbar }
            .toast($toast)
            .workspacePicker($picker, model: model)
            .workspaceSheet($showsWorkspace, model: model) { picker = .move }
            .task { await model.run() }
            .onChange(of: model.errorMessage) { _, message in
                guard let message else { return }
                toast = .error(message)
                model.errorMessage = nil
            }
            .onChange(of: model.controls.notice) { _, notice in
                guard let notice else { return }
                toast = .info(notice)
                model.controls.notice = nil
            }
            .onChange(of: model.controls.navigation) { _, navigation in
                guard let navigation else { return }
                model.controls.navigation = nil
                switch navigation {
                case .replaceWithNewChat:
                    let instance = (model.target.newChatInstance ?? 0) + 1
                    openChat(
                        .newChat(
                            profile: model.target.profile, instance: instance,
                            workspace: model.workspace.info?.workspace ?? model.target.newChatWorkspace
                        ),
                        replacingCurrent: true
                    )
                case let .push(target): openChat(target)
                }
            }
            .sheet(isPresented: $showsContext) { ContextSheet(model: model) }
            .sheet(item: commandOutput) { CommandOutputSheet(output: $0) }
            .confirmationDialog(
                confirmationTitle, isPresented: isConfirmingControl, titleVisibility: .visible, presenting: model.controls.confirmation
            ) { confirmation in
                Button(confirmationButton(for: confirmation), role: .destructive) { model.confirm(confirmation) }
                    .accessibilityIdentifier("chat.confirm")
            } message: { confirmation in
                Text(confirmationMessage(for: confirmation))
            }
            .background { DraftPersistence(composer: model.composer, save: model.saveDraft) }
            .focusedSceneValue(\.chatKeys, keys)
            .onAppear(perform: installKeys)
            .background { escapeShortcut }
            .alert("Rename session", isPresented: $isRenaming) {
                TextField(SessionSummary.untitledTitle, text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { Task { await model.rename(to: renameText) } }
            } message: {
                Text("Leave empty to clear.")
            }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            ChatToolbarTitle(model: model)
        }
        if model.controls.meter != nil || model.hasSession {
            // The gauge's slot is in the bar from the first frame (the reading arrives with the session's first event): until
            // then it holds a clear ring of the final size, so the title's slot never narrows after first paint.
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsContext = true } label: { ContextGauge(meter: model.controls.meter) }
                    .disabled(model.controls.meter == nil)
                    .accessibilityHidden(model.controls.meter == nil)
                    .accessibilityIdentifier("chat.context")
            }
        }
        if model.hasSession {
            ToolbarItem(placement: .topBarTrailing) {
                ChatOptionsMenu(
                    model: model,
                    showContext: { showsContext = true },
                    rename: {
                        renameText = model.title == SessionSummary.untitledTitle ? "" : model.title
                        isRenaming = true
                    },
                    delete: deleteChat,
                    moveToProject: { picker = .move }
                )
            }
        }
    }

    // MARK: Composer and confirmations

    /// What the replies, tool rows, attachment chips and deliveries of this chat open: the file viewer (a folder opens the file
    /// browser, in the chat's folder). The closures hold the model weakly and values only (they sit in the environment, which
    /// UIKit keeps after the screen is gone).
    private var fileLinker: ChatFileLinker {
        let folder = model.workspaceFolder
        let open = openFiles
        return ChatFileLinker(
            folder: folder, linksPaths: filesStore != nil,
            open: { [weak model] target, source in
                if target.isFolder {
                    if let launch = model?.filesLaunch(openingFolder: target.path) { open(launch) }
                } else {
                    model?.openFile(ArtifactReference(kind: .file, raw: target.path), source: source)
                }
            },
            openAttachment: { [weak model] attachment, source in model?.openFile(attachment: attachment, source: source) },
            openMedia: { [weak model] path, source in model?.openFile(ArtifactReference(kind: .media, raw: path), source: source) },
            openPreview: { [weak model] path, source in
                model?.openFile(ArtifactReference(kind: .media, raw: path), source: source, isPreview: true)
            }
        )
    }

    /// The composer's workspace pill and "Files in <project>".
    private var composerWorkspace: ComposerWorkspace {
        let isNewChat = model.storedSessionID == nil && model.target.newChatInstance != nil
        let canBrowse = filesStore != nil
        return ComposerWorkspace(
            state: model.workspace, isNewChat: isNewChat,
            tap: { if isNewChat { picker = .runIn } else { showsWorkspace = true } },
            browseTitle: canBrowse ? model.workspaceFilesTitle : nil,
            browse: canBrowse ? { openFiles(model.filesLaunch(picking: true)) } : nil
        )
    }

    private var composerActions: ComposerActions {
        ComposerActions(
            send: model.send, queue: model.queueDraft, stop: model.stop, cancelEdit: model.cancelEdit,
            editQueued: model.editQueued, deleteQueued: model.deleteQueued, sendQueuedNow: model.sendQueuedNow,
            resumeQueue: model.resumeQueue, dismissSide: model.dismissSideTask(id:),
            lastSentText: { model.lastSentUserMessage?.text }
        )
    }

    // MARK: Hardware keyboard

    /// ⌘W closes the chat, ⌘. stops the reply, ⌘R runs the last turn again.
    /// Installed once. The closures hold the model weakly and nothing of this view: the scene's focused values live in
    /// UIKit trait collections that caches keep for a long time, and a strong capture (the model, or this struct, whose
    /// `@State` holds `keys` itself) kept every chat's view model alive after its screen was popped.
    private func installKeys() {
        keys.close = { [dismiss] in dismiss() }
        keys.stop = { [weak model] in if let model, model.isRunningMirror { model.stop() } }
        keys.regenerate = { [weak model] in model?.retryLastTurn() }
        keys.send = { [weak model] in model?.send() }
    }

    /// No confirmation: the chat closes and the list it was opened from offers it back ("Chat deleted · Undo") for a few
    /// seconds; the server is asked when that window ends.
    private func deleteChat() {
        guard model.requestDelete() else { return }
        dismiss()
    }

    private func closeTopmost() {
        dismiss()
    }

    /// A sheet, dialog or alert of this screen is up: Escape belongs to it, not to the chat.
    private var hasModal: Bool {
        showsContext || model.controls.showsGoal || model.controls.commandOutput != nil || isConfirmingControl.wrappedValue
            || isRenaming || model.controls.artifacts != nil || model.controls.fileViewer != nil
    }

    /// Escape closes the chat. Its button has no size and no look; it only owns the key.
    private var escapeShortcut: some View {
        Button("Close", action: closeTopmost)
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(hasModal)
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)
    }

    private var commandOutput: Binding<CommandOutput?> {
        Binding(get: { model.controls.commandOutput }, set: { model.controls.commandOutput = $0 })
    }

    private var isConfirmingControl: Binding<Bool> {
        Binding(
            get: { model.controls.confirmation != nil },
            set: { if !$0 { model.cancelConfirmation() } }
        )
    }

    private var confirmationTitle: String {
        switch model.controls.confirmation {
        case .undo?: "Undo last turn?"
        case .compress?: "Compress context?"
        case let .rewind(request, _)?: request.kind == .edit ? "Edit and resend?" : "Regenerate from here?"
        case nil: ""
        }
    }

    private func confirmationButton(for confirmation: ControlConfirmation) -> String {
        switch confirmation {
        case .undo: "Undo"
        case .compress: "Compress"
        case let .rewind(request, _): request.kind == .edit ? "Edit & Resend" : "Regenerate"
        }
    }

    private func confirmationMessage(for confirmation: ControlConfirmation) -> String {
        switch confirmation {
        case .undo:
            "Removes your last message and Hermes's reply. The message goes back into the composer."
        case .compress:
            "Older messages are summarized to free up space. This can't be undone."
        case let .rewind(_, laterTurns):
            "This also removes the \(laterTurns) newer message\(laterTurns == 1 ? "" : "s") you sent after it, with their replies."
        }
    }
}

/// The title and subtitle (or the Bot Chat header) in the navigation bar. A view of its own: it reads the title, the
/// model and the connection status, so a streamed batch (which changes none of them) does not re-evaluate the screen.
private struct ChatToolbarTitle: View {
    let model: ChatViewModel
    @Environment(\.connectionStatus) private var connectionStatus

    var body: some View {
        if case let .bot(bot) = model.target {
            BotChatHeader(model: model, bot: bot)
        } else {
            VStack(spacing: 0) {
                Text(ChatPreview.friendly(model.title))
                    .font(.headline)
                    .fadeTruncation()
                    .lineLimit(1)
                    .contentTransition(.opacity)
                // The subtitle line is always laid out (a blank one while the model is unknown): the title never
                // moves when the model name arrives.
                Text(connectionStatus?.display?.text ?? model.modelSubtitle ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fadeTruncation()
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .animation(.smooth(duration: 0.3), value: model.title)
            .animation(.smooth(duration: 0.3), value: model.modelSubtitle)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("chat.title")
        }
    }
}

/// The "…" menu. A view of its own on purpose: Undo's availability reads the transcript (`canRewind`,
/// `lastSentUserMessage`, `isRunning`), and read from the screen's body that made the whole chrome and the composer
/// re-evaluate with every streamed batch. It reads the mirrors (`isRunningMirror`, `canUndoFromMenu`) instead.
/// What it lists, and why some entries are not here, is `ChatHeaderMenu`.
private struct ChatOptionsMenu: View {
    let model: ChatViewModel
    let showContext: () -> Void
    let rename: () -> Void
    let delete: () -> Void
    let moveToProject: () -> Void
    @Environment(\.openAgent) private var openAgent
    @Environment(\.openFiles) private var openFiles
    @Environment(\.filesStore) private var filesStore
    @Environment(\.projectsModel) private var projects

    private var menu: ChatHeaderMenu {
        var inputs = ChatHeaderMenu.Inputs()
        if case .bot = model.target { inputs.isBot = true }
        inputs.canBrowseFiles = filesStore != nil
        inputs.hasGoal = model.controls.goal != nil
        inputs.canUndo = model.canUndoFromMenu
        inputs.hasContextGauge = model.controls.meter != nil
        inputs.canManageSession = model.canManageSession
        inputs.isPinned = model.isPinned
        inputs.canMove = projects?.isSupported == true && !model.workspace.isMoving
        return ChatHeaderMenu(inputs)
    }

    var body: some View {
        let menu = menu
        Menu {
            ForEach(menu.entries, id: \.self) { entry in
                button(for: entry)
            }
            if !menu.chat.isEmpty {
                Menu(ChatHeaderMenu.chatTitle, systemImage: ChatHeaderMenu.chatSymbol) {
                    ForEach(menu.chat.filter { !$0.isDestructive }, id: \.self) { entry in
                        button(for: entry)
                    }
                    Divider()
                    ForEach(menu.chat.filter(\.isDestructive), id: \.self) { entry in
                        button(for: entry)
                    }
                }
                .accessibilityIdentifier(ChatHeaderMenu.chatIdentifier)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Chat options")
        .accessibilityIdentifier("chat.menu")
    }

    private func button(for entry: ChatMenuEntry) -> some View {
        Button(entry.title, systemImage: entry.symbol, role: entry.isDestructive ? .destructive : nil) { perform(entry) }
            .accessibilityIdentifier(entry.identifier)
    }

    private func perform(_ entry: ChatMenuEntry) {
        switch entry {
        case .agentSettings:
            if case let .bot(bot) = model.target { openAgent(bot.name) }
        case .files: openFiles(model.filesLaunch)
        case .artifacts: model.showArtifacts()
        case .setGoal: Task { await model.showGoal() }
        case .undoLastTurn: model.requestUndo()
        case .contextUsage: showContext()
        case .pin: Task { await model.togglePinned() }
        case .rename: rename()
        case .moveToProject: moveToProject()
        case .delete: delete()
        case .markUnread, .archive: break // the Chats list's verbs; the chat screen does not offer them
        }
    }
}
