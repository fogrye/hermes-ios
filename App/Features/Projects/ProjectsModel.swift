import Foundation
import HermesCore
import Observation

/// Projects as the rest of the app sees them: the all-agents project tree behind the grouped Chats list, each agent's stored
/// projects (the active one is where its new chats start), the placement of a chat in a project, and moving a chat.
/// Creating and editing projects is `ProjectsManager`.
///
/// Everything the first frame needs (the grouped list, Run In's default, a chat's header chip) comes from the snapshot the
/// last launch kept (`ListSnapshotPersistence<ProjectsSnapshot>`), read once when this is created; the server's answer
/// replaces it in place.
@MainActor
@Observable
final class ProjectsModel {
    /// The tree behind the grouped list; `nil` until the first launch with this server has loaded it.
    private(set) var tree: ProjectTree? {
        didSet { if tree != oldValue { treeDidChange() } }
    }

    /// Each agent's stored projects, by profile name (`""` is the default agent).
    private(set) var lists: [String: ProjectList] = [:] {
        didSet { if lists != oldValue { schedulePersist() } }
    }

    /// False once the host has shown it has no project tree (an older Hermes): the grouping switch is withdrawn. Kept with
    /// the snapshot, so it is known in the first frame.
    private(set) var isSupported = true {
        didSet { if isSupported != oldValue { schedulePersist() } }
    }
    var loadState: LoadState { live.state }
    /// Projects whose "Show all" is open in the grouped list.
    private(set) var expanded: Set<String> = []
    /// Bumped when the placement of chats changes without the tree changing (a chat the user just moved).
    private(set) var placementRevision = 0
    var toast: ToastMessage?

    /// How the Chats list groups its rows: by date (the default) or by project, as Desktop's "Group by". Kept per server.
    var grouping: ChatGrouping {
        didSet { if grouping != oldValue { groupingStore.save(grouping) } }
    }

    /// The chip the Chats list is narrowed by (a status, or one project), kept per server like `grouping` and read in the
    /// first frame, so the list opens as it was left. Whatever grouping is on, it narrows the rows first.
    var filter: ChatListFilter {
        didSet { if filter != oldValue { filterStore.save(filter) } }
    }

    nonisolated static let filterPrefix = "chats.filter."

    /// The project chip that is on: a chip whose project is gone (deleted, archived, another account's) is inert, and so is
    /// every project chip until the tree is known.
    var activeProjectFilter: String? {
        filter.projectID.flatMap { id in node(id: id).map(\.id) }
    }

    nonisolated static let groupingPrefix = "projects.grouping."
    /// Where the choice was kept before it was per server: one value for every account.
    nonisolated static let legacyGroupingKey = "preferences.chatGrouping"

    /// This server's choice. A choice from before it was per server goes to the first server that asks, once.
    private static func storedGrouping(_ store: PerServerDefaults<ChatGrouping>, defaults: UserDefaults) -> ChatGrouping {
        if let kept = store.load() { return kept }
        guard let legacy = defaults.string(forKey: legacyGroupingKey) else { return .date }
        defaults.removeObject(forKey: legacyGroupingKey)
        guard let adopted = ChatGrouping(rawValue: legacy) else { return .date }
        store.save(adopted)
        return adopted
    }

    @ObservationIgnored private(set) var index: ProjectIndex?
    @ObservationIgnored let service: any ProjectsServicing
    /// The host of the server this session is signed in to ("homelab.local"), for the Chats list's status line; known from the
    /// first frame (`server` is the account's URL).
    @ObservationIgnored let serverHost: String?
    @ObservationIgnored private let gateway: any GatewayServicing
    @ObservationIgnored private let groupingStore: PerServerDefaults<ChatGrouping>
    @ObservationIgnored private let filterStore: PerServerDefaults<ChatListFilter>
    @ObservationIgnored private let persistence: ListSnapshotPersistence<ProjectsSnapshot>?
    @ObservationIgnored private let live: LiveRefresh
    /// Profiles whose list is being fetched, so a burst of callers asks once.
    @ObservationIgnored private var listTasks: [String: Task<Void, Never>] = [:]
    /// Called after a chat was moved (its row takes the new folder at once).
    @ObservationIgnored var onSessionMoved: ((SessionSummary, WorkspaceMove) -> Void)?

    init(
        service: any ProjectsServicing,
        gateway: any GatewayServicing,
        server: String,
        defaults: UserDefaults,
        persistence: ListSnapshotPersistence<ProjectsSnapshot>? = nil,
        refreshCoalescing: Duration = .milliseconds(800),
        staleAfter: TimeInterval = 20,
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping () -> Date = Date.init
    ) {
        self.service = service
        self.gateway = gateway
        serverHost = URL(string: server)?.host(percentEncoded: false)
        let groupingStore = PerServerDefaults<ChatGrouping>(prefix: Self.groupingPrefix, server: server, defaults: defaults)
        let filterStore = PerServerDefaults<ChatListFilter>(prefix: Self.filterPrefix, server: server, defaults: defaults)
        self.filterStore = filterStore
        filter = filterStore.load() ?? ChatListFilter()
        self.groupingStore = groupingStore
        grouping = Self.storedGrouping(groupingStore, defaults: defaults)
        self.persistence = persistence
        live = LiveRefresh(
            gateway: gateway, configuration: .init(coalescing: refreshCoalescing, staleAfter: staleAfter), sleep: sleep, now: now,
            isTrigger: { kind in
                switch kind {
                case .sessionsChanged: true
                case let .unknown(type): type == "projects.changed"
                default: false
                }
            }
        )
        live.fetch = { [weak self] report in await self?.fetch(report: report) }
        if let snapshot = persistence?.load() {
            tree = snapshot.tree
            lists = snapshot.lists
            isSupported = snapshot.isSupported ?? true
            index = snapshot.tree.map(ProjectIndex.init)
        }
    }

    // MARK: Lifecycle

    func start() { live.start() }
    func stop() {
        onSessionMoved = nil
        live.stop()
        listTasks.values.forEach { $0.cancel() }
        listTasks = [:]
    }

    func loadIfNeeded() async { await live.loadIfNeeded() }
    func refresh() async { await live.refresh() }
    func revalidate() async { await live.revalidate() }
    func requestRefresh() { live.request() }

    private func fetch(report: Bool) async {
        let ticket = live.beginFetch()
        let profiles = Array(Set([""] + lists.keys))
        do {
            async let fetchedTree = service.projectTree(previewLimit: ProjectGrouping.previewLimit)
            async let fetchedLists = fetchLists(profiles)
            let newTree = try await fetchedTree
            let newLists = await fetchedLists
            guard live.accept(ticket) else { return }
            isSupported = true
            if newTree != tree { tree = newTree }
            if !newLists.isEmpty { lists.merge(newLists) { _, new in new } }
        } catch {
            if case DashboardError.notFound = error {
                isSupported = false
                _ = live.fail(error, message: "", hasData: true)
                return
            }
            if live.fail(error, message: "Couldn't load projects", hasData: tree != nil), report, !live.state.isFailed {
                toast = .error("Couldn't load projects")
            }
        }
    }

    /// Each profile's list; one that cannot be read (the gateway is not up yet) is left as it was.
    private func fetchLists(_ profiles: [String]) async -> [String: ProjectList] {
        let service = service
        return await withTaskGroup(of: (String, ProjectList?).self) { group in
            for profile in profiles {
                group.addTask { (profile, try? await service.projects(profile: profile.isEmpty ? nil : profile)) }
            }
            var result: [String: ProjectList] = [:]
            for await (profile, list) in group {
                if let list { result[profile] = list }
            }
            return result
        }
    }

    /// An agent's stored projects, loaded the first time they are asked for.
    func ensureList(forProfile profile: String?) async {
        let key = Self.key(profile)
        if lists[key] != nil { return }
        if let running = listTasks[key] {
            await running.value
            return
        }
        let task = Task { [service] in
            if let list = try? await service.projects(profile: profile) { lists[key] = list }
        }
        listTasks[key] = task
        await task.value
        listTasks[key] = nil
    }

    /// The list of an agent whose `projects.db` just changed (a write answers it).
    func adopt(_ list: ProjectList, forProfile profile: String?) {
        lists[Self.key(profile)] = list
        live.request()
    }

    func replaceList(forProfile profile: String?, with project: ProjectInfo) {
        let key = Self.key(profile)
        guard var list = lists[key], let position = list.projects.firstIndex(where: { $0.id == project.id }) else { return }
        list.projects[position] = project
        lists[key] = list
    }

    nonisolated static func key(_ profile: String?) -> String { ProfileScope.normalized(profile) ?? "" }

    // MARK: The grouped list

    /// The grouped layout of the loaded chats; `nil` while there is no tree to group by.
    func layout(rows: [SessionSummary], pinned: [SessionSummary], narrowing: StatusNarrowing? = nil) -> ProjectLayout? {
        _ = placementRevision
        guard let tree, let index else { return nil }
        return ProjectGrouping.layout(
            tree: tree, index: index, rows: rows, pinned: pinned, expanded: expanded, narrowing: narrowing
        )
    }

    func toggleExpanded(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    func node(id: String) -> ProjectTreeNode? { tree?.projects.first { $0.id == id } }

    /// The node of a chat's folder (what a header chip's tap opens).
    func node(for info: ChatWorkspaceInfo) -> ProjectTreeNode? {
        if let node = node(id: info.projectID) { return node }
        guard let index, let id = index.nodeID(forFolders: [info.folder]) else { return nil }
        return node(id: id)
    }

    private func treeDidChange() {
        index = tree.map(ProjectIndex.init)
        placementRevision += 1
        schedulePersist()
    }

    // MARK: Placement of a chat

    /// The chip of a chat: its stored project (or auto-discovered git repo) and branch. `nil` for Home chats, chats in a plain
    /// folder no project owns, and while there is no tree.
    func workspaceInfo(for session: SessionSummary) -> ChatWorkspaceInfo? {
        guard let tree, let index, let id = index.nodeID(for: session), let node = tree.projects.first(where: { $0.id == id }),
              !node.isNoProject, node.isDeclared || node.isGit
        else { return nil }
        return ChatWorkspaceInfo(
            projectID: node.id, name: node.label, color: node.color, icon: node.icon, branch: session.gitBranch,
            isAuto: node.isAuto, isGit: node.isGit, folder: session.cwd
        )
    }

    // MARK: Run In

    /// Whether a stored project's folder is a git checkout (per the tree; `false` while the tree is unknown).
    func isGit(_ project: ProjectInfo) -> Bool {
        guard let cwd = project.workingDirectory, let index, let id = index.nodeID(forFolders: [cwd]) else { return false }
        return node(id: id)?.isGit ?? false
    }

    /// The tree node a stored project is drawn as: its own, else the one that holds its folder (a folder two agents share).
    func nodeID(of project: ProjectInfo) -> String? {
        if node(id: project.id) != nil { return project.id }
        guard let cwd = project.workingDirectory else { return nil }
        return index?.nodeID(forFolders: [cwd])
    }

    /// How many chats the tree counts for a stored project (0 while the tree is unknown).
    func chatCount(of project: ProjectInfo) -> Int {
        nodeID(of: project).flatMap { node(id: $0) }?.sessionCount ?? 0
    }

    /// Whether an agent has any stored project: a new chat's header then offers "Run In".
    func hasProjects(forProfile profile: String?) -> Bool {
        isSupported && (lists[Self.key(profile)]?.projects.contains { !$0.archived } ?? false)
    }

    /// Where an agent's new chats start: its active project's primary folder; `nil` lets the host decide (Desktop's
    /// detached "no project" chat).
    func activeWorkspace(forProfile profile: String?) -> ChatWorkspace? {
        guard let project = lists[Self.key(profile)]?.active else { return nil }
        return workspace(of: project, folder: nil)
    }

    /// The workspace a project (and optionally one of its checkouts) stands for.
    func workspace(of project: ProjectInfo, folder: String?, branch: String? = nil) -> ChatWorkspace? {
        guard let cwd = folder ?? project.workingDirectory else { return nil }
        let node = tree.flatMap { tree in
            index?.nodeID(forFolders: [cwd]).flatMap { id in tree.projects.first { $0.id == id } }
        }
        let main = node?.lanes.first(where: \.isMain)
        let atRoot = folder == nil || folder.map(ProjectPath.key) == project.workingDirectory.map(ProjectPath.key)
        let laneBranch = branch ?? (atRoot ? main?.label : nil)
        return ChatWorkspace(
            cwd: cwd, projectID: project.id, projectName: project.name, color: project.color, icon: project.icon,
            branch: laneBranch, isGit: node?.isGit ?? false
        )
    }

    /// The chat that "New chat" opens: in the agent's active project, or without a folder.
    func newChatTarget(profile: String?, instance: Int = 0) -> ChatTarget {
        .newChat(profile: profile, instance: instance, workspace: activeWorkspace(forProfile: profile))
    }

    /// `projects.set_active`: the agent's new chats start in `projectID` (`nil`: nowhere in particular).
    func setActive(_ projectID: String?, profile: String?) async {
        let key = Self.key(profile)
        let previous = lists[key]
        if var list = previous {
            list.activeID = projectID
            lists[key] = list
        }
        do {
            let active = try await service.setActiveProject(id: projectID, profile: profile)
            if var list = lists[key], list.activeID != active {
                list.activeID = active
                lists[key] = list
            }
        } catch {
            if let previous { lists[key] = previous }
            toast = .error(ProjectErrorText.describe(error))
        }
    }

    // MARK: Nodes and projects

    /// A stored project that is in some agent's list, with the agent whose `projects.db` holds it.
    struct ProjectRef: Hashable {
        var project: ProjectInfo
        var profile: String?
    }

    func ref(forProjectID id: String) -> ProjectRef? {
        for (key, list) in lists.sorted(by: { $0.key < $1.key }) {
            if let project = list.projects.first(where: { $0.id == id }) {
                return ProjectRef(project: project, profile: key.isEmpty ? nil : key)
            }
        }
        return nil
    }

    /// Where a chat started in a node of the tree runs: the node's folder (`nil` for Home, which has none).
    func workspace(forNode id: String) -> ChatWorkspace? {
        guard let node = node(id: id), !node.isNoProject, let path = node.path else { return nil }
        return ChatWorkspace(
            cwd: path, projectID: node.id, projectName: node.label, color: node.color, icon: node.icon,
            branch: node.isGit ? node.lanes.first(where: \.isMain)?.label : nil, isGit: node.isGit
        )
    }

    /// The chats of a node: the loaded ones that belong to it plus the newest the tree itself carries.
    func chats(inNode id: String, rows: [SessionSummary]) -> [SessionSummary] {
        guard let node = node(id: id), let index else { return [] }
        var seen = Set<SessionKey>()
        var result: [SessionSummary] = []
        for row in rows where !row.hidden && !row.archived && index.nodeID(for: row) == id && seen.insert(row.key).inserted {
            result.append(row)
        }
        for preview in node.previewSessions where !preview.hidden && !preview.archived && seen.insert(preview.key).inserted {
            result.append(preview)
        }
        return ProjectGrouping.sortedByActivity(result)
    }

    // MARK: Moving a chat

    /// `session.workspace.move`: re-homes `session` to `workspace`. A server that wants the chat attached first is told so.
    @discardableResult
    func move(_ session: SessionSummary, to workspace: ChatWorkspace) async -> WorkspaceMove? {
        do {
            let result = try await moveAttaching(session, to: workspace.cwd)
            if let node = index?.nodeID(forFolders: [result.gitRepoRoot, result.cwd, workspace.cwd]) {
                index?.overrides[session.id] = node
            }
            placementRevision += 1
            onSessionMoved?(session, result)
            live.request()
            return result
        } catch {
            toast = .error(ProjectErrorText.describe(error))
            return nil
        }
    }

    private func moveAttaching(_ session: SessionSummary, to cwd: String) async throws -> WorkspaceMove {
        do {
            return try await service.moveSession(storedID: session.id, profile: session.profile, to: cwd)
        } catch {
            guard ProjectFailure(error) == .needsAttach else { throw error }
            // The server moves only a chat that is attached to this socket: attach it, then ask again.
            _ = try await gateway.resumeSession(storedID: session.id, profile: session.profile)
            return try await service.moveSession(storedID: session.id, profile: session.profile, to: cwd)
        }
    }

    // MARK: Persistence

    private func schedulePersist() {
        persistence?.save(ProjectsSnapshot(tree: tree, lists: lists, isSupported: isSupported).bounded())
    }
}

/// User-facing words for failed project calls.
enum ProjectErrorText {
    nonisolated static func describe(_ error: any Error) -> String {
        if (error as? AuthError) == .sessionExpired { return "Your session expired. Sign in again." }
        switch ProjectFailure(error) {
        case .folderTaken: return "That folder already belongs to another project."
        case .gone: return "That no longer exists. It may have been changed on another device."
        case .missingFolder: return "That folder doesn't exist on the Hermes host."
        case .busy: return "Hermes is working in this chat. Try again when the reply is done."
        case .dirtyCheckout: return "This worktree has uncommitted changes."
        case .needsAttach: return "Open the chat first, then move it."
        case let .other(message): return message.isEmpty ? ErrorText.describe(error, subject: "project") : message
        }
    }
}
