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
            .background(Theme.ground.ignoresSafeArea())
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
            ChatToolbarTitle(
                model: model,
                rename: {
                    renameText = model.title == SessionSummary.untitledTitle ? "" : model.title
                    isRenaming = true
                },
                moveToProject: { picker = .move }
            )
        }
        if model.showsContextGauge {
            // The gauge's slot is in the bar from the first frame of a chat with a session: a bare ring until the reading
            // arrives (it replaces the ring in place), so the title's slot never narrows after first paint. Always a live button.
            ToolbarItem(placement: .topBarTrailing) {
                ContextGaugeButton(meter: model.controls.meter) { showsContext = true }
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
    @Environment(\.botsDirectory) private var botsDirectory
    @Environment(\.projectsModel) private var projects
    @Environment(\.openChat) private var openChat
    @State private var showsCard = false
    let rename: () -> Void
    let moveToProject: () -> Void

    private var currentBadge: AgentBadge { botsDirectory?.avatarBadge(forProfile: model.target.profile) ?? .hermes }

    /// A new chat that nothing was sent in yet: its title is the agent menu.
    private var isEmptyNewChat: Bool {
        if case .newChat = model.target { return !model.hasSession }
        return false
    }

    /// The same agents, in the same order, as the compose button's "New Chat with…" menu.
    private var agents: [BotProfile] {
        let all = botsDirectory?.bots ?? []
        let defaultAgent = all.first(where: \.isDefault) ?? BotProfile(name: "default", isDefault: true)
        return [defaultAgent] + BotsViewModel.sorted(all.filter { !$0.isDefault })
    }

    private var currentAgentName: String {
        let badge = botsDirectory?.avatarBadge(forProfile: model.target.profile) ?? .hermes
        return badge.name
    }

    /// Switches this empty chat to `agent`'s new chat, in its place (the way `/new` and "Run In" replace a chat).
    /// The draft is not carried over: a draft belongs to the chat it was typed in.
    private func switchAgent(to profile: String?) {
        guard ProfileScope.normalized(profile) != model.target.profile else { return }
        let instance = (model.target.newChatInstance ?? 0) + 1
        let target = projects?.newChatTarget(profile: profile, instance: instance) ?? .newChat(profile: profile, instance: instance)
        openChat(target, replacingCurrent: true)
    }

    private func menuIcon(_ bot: BotProfile) -> Image {
        let badge = botsDirectory?.avatarBadge(forProfile: bot.name) ?? .hermes
        let renderer = ImageRenderer(content: AvatarView(badge: badge, size: 24))
        renderer.scale = 3
        return renderer.uiImage.map { Image(uiImage: $0).renderingMode(.original) } ?? Image(systemName: "person.circle")
    }

    private var titleText: some View {
        Text(ChatPreview.friendly(model.title))
            .font(.headline)
            .fadeTruncation()
            .lineLimit(1)
            .contentTransition(.opacity)
    }

    private static var ellipsisWidth: CGFloat {
        ("\u{2026}" as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .headline)]).width
    }

    /// The agent's name: the idle line under the title (the model and effort live in the composer pill).
    private var detail: String? {
        let agent = botsDirectory?.lookSnapshot(forProfile: model.target.profile)?.title
        return agent?.isEmpty == false ? agent : nil
    }

    /// "agent", or while a turn runs "agent · working" with a blue dot (the same one line, in place).
    @ViewBuilder private var subtitle: some View {
        if model.composer.isAwaitingRequest {
            let agent = botsDirectory?.lookSnapshot(forProfile: model.target.profile)?.title ?? "Hermes"
            HStack(spacing: 5) {
                Circle().fill(Theme.needsInput).frame(width: 6, height: 6)
                Text("\(agent) · waiting for you").fadeTruncation().lineLimit(1)
            }
            .font(Font.meta(.caption2))
            .foregroundStyle(Theme.waitingInk)
        } else if model.isRunningMirror {
            let agent = botsDirectory?.lookSnapshot(forProfile: model.target.profile)?.title ?? "Hermes"
            HStack(spacing: 5) {
                Circle().fill(Theme.working).frame(width: 6, height: 6)
                WorkingLabel(text: "\(agent) · working", since: model.composer.turnStartedAt)
            }
            .font(Font.meta(.caption2))
            .foregroundStyle(Theme.working)
        } else {
            Text(detail ?? " ")
                .font(Font.meta(.caption2))
                .foregroundStyle(Theme.ink3)
                .fadeTruncation()
                .lineLimit(1)
                .contentTransition(.opacity)
        }
    }

    var body: some View {
        if case let .bot(bot) = model.target {
            BotChatHeader(model: model, bot: bot)
        } else if isEmptyNewChat {
            Menu {
                Picker("New Chat with…", selection: Binding(get: { model.target.profile }, set: { switchAgent(to: $0) })) {
                    ForEach(agents) { bot in
                        Label { Text(bot.title) } icon: { menuIcon(bot) }
                            .tag(ProfileScope.normalized(bot.name))
                    }
                }
            } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        Text("New chat with \(currentAgentName)")
                            .font(.system(.body, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                            .fadeTruncation()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.ink2)
                    }
                    Text(" ")
                        .font(Font.meta(.caption2))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                }
            }
            .accessibilityLabel("New chat with \(currentAgentName)")
            .accessibilityHint("Choose another agent")
            .accessibilityIdentifier("chat.title")
        } else {
            let title = ChatPreview.friendly(model.title)
            let content = VStack(spacing: 0) {
                HStack(spacing: 4) {
                    // Fits: its own width. Too long: it fills the room and the faded end, which `Text` draws short of the
                    // edge by the width of its ellipsis, is pulled back to the edge so the chevron hugs it.
                    ViewThatFits(in: .horizontal) {
                        titleText.fixedSize(horizontal: true, vertical: false)
                        titleText.padding(.trailing, -Self.ellipsisWidth)
                    }
                    if model.canManageSession {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.ink2)
                    }
                }
                // The subtitle line is always laid out: the title never moves when the first reading arrives.
                subtitle
            }
            if model.canManageSession {
                // The popover and the button live in UIKit's presentation machinery after the screen is popped: they hold the
                // model weakly and the card's state through a binding, never this struct.
                let card = $showsCard
                let agentName = currentAgentName
                let badge = currentBadge
                let renameAction = rename
                let moveAction = moveToProject
                Button { card.wrappedValue = true } label: { content }
                    .buttonStyle(.plain)
                    .popover(isPresented: card, arrowEdge: .top) { [weak model] in
                        if let model {
                            ChatTitleCard(
                                model: model, title: title, agentName: agentName, badge: badge,
                                close: { card.wrappedValue = false },
                                rename: { card.wrappedValue = false; renameAction() },
                                moveToProject: { card.wrappedValue = false; moveAction() }
                            )
                            .presentationCompactAdaptation(.popover)
                        }
                    }
                    .animation(.smooth(duration: 0.3), value: model.title)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Shows the full title")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("chat.title")
            } else {
                content
                    .animation(.smooth(duration: 0.3), value: model.title)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("chat.title")
            }
        }
    }
}

/// The full title (wrapped, no line limit), the agent and project, and the Chat submenu's non-destructive actions.
private struct ChatTitleCard: View {
    let model: ChatViewModel
    let title: String
    let agentName: String
    let badge: AgentBadge
    let close: () -> Void
    let rename: () -> Void
    let moveToProject: () -> Void
    @Environment(\.projectsModel) private var projects
    @AccessibilityFocusState private var focused: Bool

    private var entries: [ChatMenuEntry] {
        var inputs = ChatHeaderMenu.Inputs()
        inputs.canManageSession = model.canManageSession
        inputs.isPinned = model.isPinned
        inputs.canMove = projects?.isSupported == true && !model.workspace.isMoving
        return ChatHeaderMenu(inputs).chat.filter { !$0.isDestructive }
    }

    var body: some View {
        card
            .frame(width: 310)
            .presentationBackground(.regularMaterial)
            .accessibilityAction(.escape, close)
            .onAppear { focused = true }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($focused)
                    .accessibilityIdentifier("chat.titleCard.title")
                HStack(spacing: 6) {
                    AvatarView(badge: badge, size: 18)
                    Text(agentName)
                    if let project = model.workspace.info?.name {
                        Text("·").foregroundStyle(Theme.ink3)
                        Text(project).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
            }
            .padding(12)
            Divider().padding(.horizontal, 8)
            ForEach(entries, id: \.self) { entry in
                Button {
                    switch entry {
                    case .pin: close(); Task { await model.togglePinned() }
                    case .rename: rename()
                    case .moveToProject: moveToProject()
                    default: break
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: entry.symbol).frame(width: 22)
                        Text(entry.title)
                    }
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(entry.identifier)
            }
        }
        .padding(6)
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
        inputs.hasContextGauge = model.showsContextGauge
        inputs.canManageSession = model.canManageSession
        inputs.isPinned = model.isPinned
        inputs.canMove = projects?.isSupported == true && !model.workspace.isMoving
        return ChatHeaderMenu(inputs)
    }

    var body: some View {
        let menu = menu
        Menu {
            let lists: [ChatMenuEntry] = [.agentSettings, .files, .artifacts, .contextUsage]
            let first = menu.entries.filter(lists.contains), second = menu.entries.filter { !lists.contains($0) }
            ForEach(first, id: \.self) { entry in
                button(for: entry)
            }
            if !first.isEmpty, !second.isEmpty || !menu.chat.isEmpty { Divider() }
            ForEach(second, id: \.self) { entry in
                button(for: entry)
            }
            if !second.isEmpty, !menu.chat.isEmpty { Divider() }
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
