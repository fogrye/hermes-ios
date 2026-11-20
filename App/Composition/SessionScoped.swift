import Foundation

/// Something that lives and works for as long as one account is signed in: `AppSession` keeps every such object in one
/// list and stops them all when the session ends, so a feature added later cannot be forgotten (an upload loop that kept
/// sending to the old server after sign-out was exactly that). `stop()` cancels the object's own tasks and clears the
/// callbacks it was given.
@MainActor
protocol SessionScoped: AnyObject {
    func stop() async
}

extension ChatListViewModel: SessionScoped {}
extension ProjectsModel: SessionScoped {}
extension AwaitingInput: SessionScoped {}
extension RunningTools: SessionScoped {}
extension BotsViewModel: SessionScoped {}
extension CronViewModel: SessionScoped {}
extension RoomsViewModel: SessionScoped {}
extension LiveActivityCoordinator: SessionScoped {}
extension NotificationRegistry: SessionScoped {}
extension ShareContextPublisher: SessionScoped {}
extension FilesStore: SessionScoped {}

extension HistoryPrefetcher: SessionScoped {}

/// Short tasks a session starts for itself (a refresh after returning to the foreground, the clean-up after an agent was
/// deleted). Kept, so that ending the session cancels the ones still running.
@MainActor
final class SessionTasks: SessionScoped {
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var isStopped = false

    func run(_ body: @escaping @MainActor () async -> Void) {
        guard !isStopped else { return }
        let id = UUID()
        tasks[id] = Task { [weak self] in
            await body()
            self?.tasks[id] = nil
        }
    }

    func stop() {
        isStopped = true
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
    }
}

/// The agent pages and memory screens by profile name, kept for the session so that reopening one shows what it last knew
/// at once.
@MainActor
final class AgentScreens: SessionScoped {
    private var pages: [String: AgentPageViewModel] = [:]
    private var memoryModels: [String: MemoryViewModel] = [:]

    /// The page of agent `name`, made by `make` on first use.
    func page(named name: String, make: () -> AgentPageViewModel) -> AgentPageViewModel {
        if let page = pages[name] { return page }
        let page = make()
        pages[name] = page
        return page
    }

    /// The memory screen of agent `name`, made by `make` on first use.
    func memory(for name: String, make: () -> MemoryViewModel) -> MemoryViewModel {
        if let model = memoryModels[name] { return model }
        let model = make()
        memoryModels[name] = model
        return model
    }

    /// The agent is gone: its page and memory screen go.
    func forget(_ name: String) {
        pages[name] = nil
        memoryModels[name]?.stop()
        memoryModels[name] = nil
    }

    func stop() {
        pages.values.forEach { $0.stop() }
        memoryModels.values.forEach { $0.stop() }
    }
}
