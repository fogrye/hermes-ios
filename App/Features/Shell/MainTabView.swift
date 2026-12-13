import HermesCore
import HermesShare
import SwiftUI

enum AppTab: Hashable {
    case chats, bots, scheduled, settings
}

/// The signed-in shell: Chats / Bots / Scheduled / Settings, each in its own navigation stack.
struct MainTabView: View {
    let session: AppSession
    @Environment(\.scenePhase) private var scenePhase
    /// A tap on a notification waits here until this shell exists (a cold start opens the app first).
    private let notificationRouter = NotificationRouter.shared
    @State private var selection: AppTab = .chats
    @State private var tabFade = TabSwitchFade()
    @State private var chatsPath = NavigationPath()
    @State private var botsPath = NavigationPath()
    @State private var scheduledPath = NavigationPath()
    @State private var settingsPath = NavigationPath()
    @State private var newAgentSeed: NewAgentSeed?
    @State private var newRoomModel: NewRoomViewModel?
    @State private var showsAgentPicker = false
    @State private var showsShortcuts = false
    @State private var shellKeys = ShellKeyActions()
    /// The file browser's sheet (opened from a chat's menu, a project, Settings).
    @State private var filesLaunch: FilesLaunch?
    /// What each tab's stack shows (see `ChatStackLedger`).
    @State private var chatsLedger = ChatStackLedger()
    @State private var botsLedger = ChatStackLedger()
    @State private var scheduledLedger = ChatStackLedger()
    @State private var settingsLedger = ChatStackLedger()

    /// A bot's waiting Bot Chat is hidden from the Chats list: it badges the Bots tab, whose row marks it.
    private var badges: (chats: Int, bots: Int) {
        let botChats = session.bots.bots.compactMap(\.canonicalSession).flatMap { [$0.id, $0.openID] }
            + session.chatList.hiddenRows.map(\.id)
        return session.awaitingInput.badges(botSessionIDs: Set(botChats))
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: AppTab.chats) {
                NavigationStack(path: $chatsPath) {
                    ChatListView(
                        model: session.chatList, bots: session.bots, projects: session.projects,
                        open: { chatsPath.append($0) }
                    )
                        .chatDestinations(session: session)
                        .agentDestinations(session: session)
                }
                .environment(\.chatStack, chatsLedger)
                .tint(Theme.ink)
                // Inside a tab, so the anchor's controller sits below the tab bar controller.
                .tabSwitchFade(tabFade)
            }
            .badge(badges.chats)
            .accessibilityIdentifier("tab.chats")

            Tab("Bots", systemImage: "person.2", value: AppTab.bots) {
                NavigationStack(path: $botsPath) {
                    BotsView(
                        model: session.bots,
                        openAgent: { botsPath.append(AgentRoute(name: $0)) },
                        setPinned: { bot, pinned in Task { await session.agentPage(named: bot.name).setPinned(pinned) } },
                        setHidden: { bot, hidden in Task { await session.agentPage(named: bot.name).setHidden(hidden) } },
                        rooms: session.rooms,
                        roomResolver: session.roomsEnvironment?.resolver ?? RoomMemberResolver(bots: nil),
                        newRoom: { openNewRoom() }
                    )
                    .chatDestinations(session: session)
                    .agentDestinations(session: session)
                    .navigationDestination(for: RoomRoute.self) { route in
                        if let environment = session.roomsEnvironment {
                            // The id gives a room that replaces another one at the same stack position (a share for a group
                            // chat while another one is open) its own view model, as `chatDestinations` does for chats.
                            RoomHost(route: route, environment: environment, session: session) {
                                if !botsPath.isEmpty { botsPath.removeLast() }
                                Task { await session.rooms?.refresh() }
                            }
                            .id(route.roomID)
                            .reportsOpenChat(to: session.openChats) { route.roomID }
                        }
                    }
                }
                .environment(\.chatStack, botsLedger)
                .tint(Theme.ink)
            }
            .badge(badges.bots)
            .accessibilityIdentifier("tab.bots")

            Tab("Schedules", systemImage: "clock.arrow.circlepath", value: AppTab.scheduled) {
                NavigationStack(path: $scheduledPath) {
                    CronView(model: session.cron, bots: session.bots, makeEditor: session.makeCronEditor)
                        .chatDestinations(session: session)
                        .agentDestinations(session: session)
                }
                .environment(\.chatStack, scheduledLedger)
                .tint(Theme.ink)
            }
            .accessibilityIdentifier("tab.scheduled")

            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack(path: $settingsPath) {
                    SettingsView(model: session.settings, bots: session.bots, status: session.status)
                        .agentDestinations(session: session)
                        .chatDestinations(session: session)
                }
                .environment(\.chatStack, settingsLedger)
                .tint(Theme.ink)
            }
            .accessibilityIdentifier("tab.settings")
        }
        .tabBarMinimizeBehavior(.never)
        // Selected tab item in signal ink; each tab's contents re-tint to ink above.
        .tint(Theme.signalInk)
        .onAppear {
            chatsLedger.depthOfStack = { [$chatsPath] in $chatsPath.wrappedValue.count }
            botsLedger.depthOfStack = { [$botsPath] in $botsPath.wrappedValue.count }
            scheduledLedger.depthOfStack = { [$scheduledPath] in $scheduledPath.wrappedValue.count }
            settingsLedger.depthOfStack = { [$settingsPath] in $settingsPath.wrappedValue.count }
            installShellKeys()
        }
        .onChange(of: scenePhase) { _, phase in
            session.scenePhaseChanged(isActive: phase == .active)
            if phase == .active { openShare(id: nil) }
            if phase == .background { session.sceneEnteredBackground() }
        }
        .onOpenURL { openLink($0) }
        // Siri, the Action button or `hermes://voice`: a new chat that starts in voice mode.
        .onChange(of: session.voice.startRequestCount) { _, _ in openVoiceChat() }
        // A tap on a notification (the router holds it until a shell exists).
        .onChange(of: notificationRouter.pending) { _, _ in openNotificationLink() }
        // A share that waited while the app was signed out or closed.
        .task {
            openShare(id: nil)
            if session.voice.hasPendingStart { openVoiceChat() }
            openNotificationLink()
        }
        .focusedSceneValue(\.shellKeys, shellKeys)
        .sheet(isPresented: $showsAgentPicker) {
            NewChatAgentSheet(agents: NewChatAgentSheet.ordered(session.bots.bots)) { bot in
                startChat(profile: bot.name)
            }
        }
        .sheet(isPresented: $showsShortcuts) { ShortcutListView() }
        .environment(\.connectionStatus, session.status)
        .environment(\.awaitingInput, session.awaitingInput)
        .environment(\.chatPreviews, session.transcripts.previews)
        .environment(\.runningTools, session.runningTools)
        .environment(\.openChat, OpenChatAction { target, mode in openChat(target, mode: mode) })
        .environment(\.newAgent, NewAgentAction { cloneFrom in newAgentSeed = NewAgentSeed(cloneFrom: cloneFrom) })
        .environment(\.botsDirectory, session.bots)
        .environment(\.openAgent, OpenAgentAction { name in openAgent(name) })
        .environment(\.openProject, OpenProjectAction { route in openProject(route) })
        .environment(\.projectsModel, session.projects)
        .environment(\.openFiles, OpenFilesAction { launch in filesLaunch = launch })
        .environment(\.filesStore, session.files)
        .environment(\.liveActivityPush, session.liveActivity.serverPush)
        .environment(\.notificationRegistry, session.notifications)
        .environment(\.proxySession, ProxySessionState(
            lapsed: session.proxyLapsed, isSigningIn: session.isSigningInToProxy,
            isBehindProxy: session.account.isBehindSignInProxy, isReconnecting: session.isReconnecting,
            signIn: { Task { await session.signInToProxy() } },
            reconnect: { Task { await session.reconnect() } }
        ))
        .proxySessionPrompt(session: session)
        .sheet(item: $newAgentSeed) { seed in
            NewAgentView(model: session.makeNewAgentModel(cloneFrom: seed.cloneFrom)) { agent, notice in
                newAgentSeed = nil
                selection = .bots
                botsPath = NavigationPath()
                botsPath.append(ChatTarget.bot(agent))
                if let notice { session.bots.toast = .error(notice) }
            }
        }
        .sheet(isPresented: Binding(get: { newRoomModel != nil }, set: { if !$0 { newRoomModel = nil } })) {
            if let model = newRoomModel { NewRoomView(model: model) }
        }
        .sheet(item: $filesLaunch) { launch in
            if let store = session.files { FilesSheet(launch: launch, store: store) }
        }
    }

    // MARK: Hardware keyboard

    /// Installed once in `onAppear`; the scene value keeps one identity (see `ShellKeyActions`).
    private func installShellKeys() {
        shellKeys.newChat = { startChat(profile: nil) }
        shellKeys.newChatWithAgent = { showsAgentPicker = true }
        shellKeys.searchChats = { searchChats() }
        shellKeys.select = { selection = $0 }
        shellKeys.showShortcuts = { showsShortcuts = true }
    }

    /// A new chat on top of the Chats list; its model starts voice mode when it opens (`takePendingStart`).
    private func openVoiceChat() {
        selection = .chats
        chatsPath = NavigationPath()
        chatsPath.append(ChatTarget.newChat(profile: nil, instance: session.voice.startRequestCount))
    }

    /// ⌘N / ⇧⌘N: a new chat on the Chats tab, on top of the list.
    private func startChat(profile: String?) {
        selection = .chats
        chatsPath = NavigationPath()
        chatsPath.append(session.projects.newChatTarget(profile: profile))
    }

    /// ⌘K / ⌘F: back to the Chats list with its search field open.
    private func searchChats() {
        let wasDeep = selection != .chats || !chatsPath.isEmpty
        selection = .chats
        chatsPath = NavigationPath()
        Task {
            // Let the list come back before the field opens.
            if wasDeep { try? await Task.sleep(for: .milliseconds(400)) }
            session.chatList.searchRequests += 1
        }
    }

    /// Pushes `target` onto the selected tab's stack; `.replaceCurrent` swaps the chat that asked for it, `.revealOrReplace`
    /// goes back to the screen that already shows it (else swaps like `.replaceCurrent`).
    private func openChat(_ target: ChatTarget, mode: OpenChatAction.Mode) {
        func apply(_ path: inout NavigationPath, _ ledger: ChatStackLedger) {
            if mode == .revealOrReplace, case let .session(summary) = target, let depth = ledger.depth(showing: summary.id) {
                path.removeLast(ChatStackLedger.popCount(toDepth: depth, from: path.count))
                return
            }
            if mode != .push, !path.isEmpty { path.removeLast() }
            path.append(target)
        }
        switch selection {
        case .chats: apply(&chatsPath, chatsLedger)
        case .bots: apply(&botsPath, botsLedger)
        case .scheduled: apply(&scheduledPath, scheduledLedger)
        case .settings: apply(&settingsPath, settingsLedger)
        }
    }

    /// Pushes a project screen (the Projects list, a project's chats) onto the selected tab's stack.
    private func openProject(_ route: ProjectRoute) {
        switch selection {
        case .chats: chatsPath.append(route)
        case .bots: botsPath.append(route)
        case .scheduled: scheduledPath.append(route)
        case .settings: settingsPath.append(route)
        }
    }

    /// "New Group Chat": the sheet picks the bots; the new room opens on the Bots tab.
    private func openNewRoom() {
        guard let environment = session.roomsEnvironment else { return }
        newRoomModel = environment.makeNewRoomViewModel { room in
            newRoomModel = nil
            session.rooms?.add(room)
            selection = .bots
            botsPath = NavigationPath()
            botsPath.append(RoomRoute(room: room))
        }
    }

    /// A tap on a Live Activity (`hermes://chat?session=…&profile=…`) opens that chat on top of the Chats tab.
    private func openLink(_ url: URL) {
        if let voice = VoiceLink.parse(url) {
            if voice == .start { session.voice.requestStart() }
            return
        }
        if let share = ShareDeepLink.parse(url) {
            openShare(id: share)
            return
        }
        if let notification = NotificationLink.parse(url) {
            openNotification(notification)
            return
        }
        guard let link = LiveActivityShared.parseChatURL(url) else { return }
        selection = .chats
        chatsPath = NavigationPath()
        guard let id = link.storedSessionID else { return }
        Task {
            let target = await session.chatTarget(storedID: id, profile: link.profile)
            session.openAtEnd(target)
            // Another link or a tap may have moved the stack while the lists loaded.
            chatsPath = NavigationPath()
            chatsPath.append(target)
        }
    }

    /// A tap on a notification: its link opens when it is this server's.
    private func openNotificationLink() {
        guard let link = notificationRouter.take() else { return }
        guard link.server == nil || link.server == session.serverID else { return }
        openLink(link.url)
    }

    /// A group chat's notification opens the room on the Bots tab; a job's opens its page on the Schedules tab.
    private func openNotification(_ link: NotificationLink) {
        switch link {
        case let .room(id):
            selection = .bots
            botsPath = NavigationPath()
            Task {
                await session.rooms?.loadIfNeeded()
                guard let room = session.rooms?.rooms.first(where: { $0.id == id })?.room else { return }
                session.openAtEnd(room: room)
                botsPath = NavigationPath()
                botsPath.append(RoomRoute(room: room))
            }
        case let .schedule(job):
            selection = .scheduled
            scheduledPath = NavigationPath()
            scheduledPath.append(CronRoute(jobID: job))
        }
    }

    /// What the Share extension left (`hermes://share?id=…`, or whatever waits when the app was opened by hand): the
    /// chat it is for opens (a chat on the Chats tab, a Bot Chat or a group chat on the Bots tab) and its composer starts
    /// with the shared text and files.
    private func openShare(id: String?) {
        Task {
            guard let share = await session.shareInbox.claim(id: id) else { return }
            let opening = await session.shareOpening(for: share.manifest.destination)
            session.shareInbox.register(share, for: opening)
            switch opening {
            case let .chat(target):
                session.openAtEnd(target)
                selection = .chats
                chatsPath = NavigationPath()
                chatsPath.append(target)
            case let .botChat(target):
                session.openAtEnd(target)
                selection = .bots
                botsPath = NavigationPath()
                botsPath.append(target)
            case let .room(room):
                session.openAtEnd(room: room)
                selection = .bots
                botsPath = NavigationPath()
                botsPath.append(RoomRoute(room: room))
            }
        }
    }

    /// Pushes an agent's page onto the selected tab's stack (from a Bot Chat's header).
    private func openAgent(_ name: String) {
        switch selection {
        case .chats: chatsPath.append(AgentRoute(name: name))
        case .bots: botsPath.append(AgentRoute(name: name))
        case .scheduled: scheduledPath.append(AgentRoute(name: name))
        case .settings: settingsPath.append(AgentRoute(name: name))
        }
    }
}

/// Builds the chat screen for a `ChatTarget`, with its view model, in the very first frame of the push: the navigation
/// title, toolbar and (for a chat seen before) the transcript are all there while the screen slides in.
///
/// The navigation destination closure re-runs whenever the tab view re-renders, so this view is created many times
/// per push; the model is created lazily by the first `body` and kept by `holder` (`@State`), which makes it exactly
/// one model per pushed screen. Only the empty holder is allocated per `init`.
struct ChatScreen: View {
    let target: ChatTarget
    let session: AppSession
    @State private var holder = ChatModelHolder()
    @Environment(\.chatStack) private var stack

    var body: some View {
        let model = holder.model { session.makeChatViewModel(for: target) }
        // Reported once per screen: the first evaluation is the push, so the stack is as deep as this screen sits.
        stack?.register(holder) { [weak model] in model?.storedSessionID }
        return ChatView(model: model)
            .reportsOpenChat(to: session.openChats) { [weak model] in model?.storedSessionID }
            .onChange(of: model.storedSessionID) { _, _ in session.openChats.changed() }
    }
}

/// Creates a pushed chat's view model on first use and hands the same one back afterwards.
@MainActor
final class ChatModelHolder {
    private var created: ChatViewModel?

    func model(make: () -> ChatViewModel) -> ChatViewModel {
        if let created { return created }
        let model = make()
        created = model
        return model
    }
}

extension View {
    /// Registers `ChatTarget` navigation for the enclosing stack.
    func chatDestinations(session: AppSession) -> some View {
        navigationDestination(for: ChatTarget.self) { target in
            // The id gives a chat that replaces another at the same stack position (`/new`) its own view model.
            ChatScreen(target: target, session: session)
                .id(target.id)
        }
        .navigationDestination(for: ProjectRoute.self) { route in
            ProjectRouteView(route: route, session: session)
        }
    }
}
