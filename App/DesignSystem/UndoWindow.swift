import Foundation
import Observation

/// The state machine behind "Chat deleted · Undo": a destructive change the screen has already applied, which the server
/// hears of only when the window ends, so a row leaves a list once and nothing pops back.
///
/// One change is open at a time, the one the toast shows. A new change settles the open one at once (as in Mail), so a
/// quick second delete never loses the first. A change is settled (its `commit` runs) when
/// - the window ends (`duration`, an injected clock in tests),
/// - another change is offered,
/// - `flush()` is called (the app goes to the background, or the screen that owns the toast goes away).
/// `undo()` inside the window runs the change's `undo` instead and nothing is ever sent. `commit` owns its failure: it puts
/// the row back and says so (the window only runs it). Nothing is persisted: a change still open when the process dies is
/// never sent, and the row is simply there again on the next launch.
@MainActor
@Observable
final class UndoWindow {
    /// What the toast shows. A new change is a new identity (the toast animates in again).
    struct Notice: Identifiable, Equatable {
        let id: UUID
        let message: String
    }

    /// The open change, offered back for the length of the window; `nil` when there is none.
    private(set) var notice: Notice?

    @ObservationIgnored private let duration: Duration
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private var open: Open?
    /// Commits that are running (a settled change is no longer undoable, but `flush()` waits for it).
    @ObservationIgnored private var commits: [UUID: Task<Void, Never>] = [:]

    private struct Open {
        let id: UUID
        let undo: @MainActor () -> Void
        let commit: @MainActor () async -> Void
        let timer: Task<Void, Never>
    }

    init(duration: Duration = .seconds(5), sleep: @escaping Sleep = Sleeper.real) {
        self.duration = duration
        self.sleep = sleep
    }

    /// Whether a change is open (the toast is up and Undo works).
    var isOpen: Bool { open != nil }

    /// Whether a change is open or a settled one is still being sent: what a background flush has to wait for.
    var hasPendingWork: Bool { open != nil || !commits.isEmpty }

    /// Opens a change the screen has applied already. `undo` takes it back on screen; `commit` sends it to the server and
    /// handles a failure (restores and reports).
    func offer(
        _ message: String,
        undo: @escaping @MainActor () -> Void,
        commit: @escaping @MainActor () async -> Void
    ) {
        settle()
        let id = UUID()
        let timer = Task { [weak self, sleep, duration] in
            do { try await sleep(duration) } catch { return }
            self?.expire(id)
        }
        open = Open(id: id, undo: undo, commit: commit, timer: timer)
        notice = Notice(id: id, message: message)
    }

    /// Takes the open change back (the Undo button). Does nothing when `id` is not the open change anymore.
    func undo(_ id: UUID? = nil) {
        guard let current = open, id == nil || id == current.id else { return }
        current.timer.cancel()
        open = nil
        notice = nil
        current.undo()
    }

    /// Sends the open change now and waits for every commit in flight, including one that was settled earlier or that
    /// starts while waiting: the app is leaving the foreground, or the screen that shows the toast is going away.
    func flush() async {
        settle()
        while let (id, task) = commits.first {
            await task.value
            commits[id] = nil
        }
    }

    private func expire(_ id: UUID) {
        guard open?.id == id else { return }
        settle()
    }

    /// The open change is final: its toast goes and its commit starts.
    private func settle() {
        guard let current = open else { return }
        current.timer.cancel()
        open = nil
        notice = nil
        let id = current.id
        commits[id] = Task { [weak self] in
            await current.commit()
            self?.commits[id] = nil
        }
    }
}
