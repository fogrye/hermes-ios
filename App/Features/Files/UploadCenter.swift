import Foundation
import HermesCore
import HermesMedia
import Observation

/// The uploads of the signed-in account: files picked from Photos, Files or the camera on their way into a folder of the host.
/// They go one at a time, whichever folder's screen is open, and carry on while the user browses elsewhere.
@MainActor
@Observable
final class UploadCenter {
    struct Job: Identifiable, Equatable {
        enum State: Equatable {
            case waiting
            case uploading(TransferProgress?)
            /// The folder has a file of that name: the user picks Replace, Keep Both or Skip.
            case needsDecision
            case done
            case failed(String)
        }

        let id = UUID()
        var staged: StagedUpload
        /// The folder it goes into.
        var folder: String
        /// The name it gets there (Keep Both changes it).
        var name: String
        var overwrite = false
        var state: State

        var isActive: Bool {
            switch state {
            case .waiting, .uploading, .needsDecision: true
            case .done, .failed: false
            }
        }
    }

    enum Decision: Equatable {
        case replace, keepBoth, skip
    }

    private(set) var jobs: [Job] = []

    @ObservationIgnored private let service: any FilesServicing
    /// Called after a file landed in `folder`.
    @ObservationIgnored var onFolderChanged: ((String) -> Void)?
    /// The names each folder had when its uploads were queued (lower-cased): the collision check needs no request.
    @ObservationIgnored private var knownNames: [String: Set<String>] = [:]
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var current: (id: UUID, task: Task<FileEntry, any Error>)?

    init(service: any FilesServicing) {
        self.service = service
    }

    // MARK: Queries

    func jobs(in folder: String) -> [Job] { jobs.filter { FilePaths.isSame($0.folder, folder) } }

    /// The upload that waits for the user's answer, if any.
    var pendingConflict: Job? { jobs.first { $0.state == .needsDecision } }

    /// Returns when the queue has gone through every upload that is ready to go (tests and callers that chain on the end).
    func waitUntilIdle() async {
        while let runner { await runner.value }
    }

    // MARK: Queueing

    /// Queues `files` for `folder`. `existingNames` are the names the folder shows now: a file of the same name (compared
    /// without case, like a Mac's file system) asks for a decision before anything is sent.
    func enqueue(_ files: [StagedUpload], into folder: String, existingNames: [String]) {
        guard !isStopped else {
            files.forEach { $0.remove() }
            return
        }
        var taken = knownNames[folder] ?? []
        taken.formUnion(existingNames.map { $0.lowercased() })
        for file in files {
            let collides = taken.contains(file.filename.lowercased())
            taken.insert(file.filename.lowercased())
            jobs.append(Job(staged: file, folder: folder, name: file.filename, state: collides ? .needsDecision : .waiting))
        }
        knownNames[folder] = taken
        startRunner()
    }

    func decide(_ decision: Decision, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].state == .needsDecision else { return }
        switch decision {
        case .replace:
            jobs[index].overwrite = true
            jobs[index].state = .waiting
        case .keepBoth:
            let siblings = jobs.filter { $0.folder == jobs[index].folder && $0.id != id }.map(\.name)
            let taken = Set(knownNames[jobs[index].folder] ?? []).union(siblings.map { $0.lowercased() })
            let name = FilePaths.uniqueName(jobs[index].name, avoiding: taken)
            jobs[index].name = name
            knownNames[jobs[index].folder, default: []].insert(name.lowercased())
            jobs[index].overwrite = false
            jobs[index].state = .waiting
        case .skip:
            remove(id)
        }
        startRunner()
    }

    /// Stops the upload (the one in flight is cancelled; one that has not started is dropped).
    func cancel(_ id: UUID) {
        if current?.id == id {
            current?.task.cancel()
        } else {
            remove(id)
        }
    }

    func cancelAll(in folder: String) {
        for job in jobs(in: folder) where job.isActive { cancel(job.id) }
    }

    func retry(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), case .failed = jobs[index].state else { return }
        jobs[index].state = .waiting
        startRunner()
    }

    /// Clears the failures of `folder` from view.
    func dismissFailures(in folder: String) {
        for job in jobs(in: folder) {
            if case .failed = job.state { remove(job.id) }
        }
    }

    private func remove(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].staged.remove()
        jobs.remove(at: index)
    }

    // MARK: Running

    /// The session ended: the upload in flight is cancelled, the queue is dropped (its staged files with it) and nothing
    /// is sent again, whatever is enqueued afterwards.
    func stop() {
        isStopped = true
        runner?.cancel()
        runner = nil
        current?.task.cancel()
        for job in jobs { job.staged.remove() }
        jobs = []
        knownNames = [:]
    }

    private func startRunner() {
        guard !isStopped, runner == nil, jobs.contains(where: { $0.state == .waiting }) else { return }
        runner = Task { [weak self] in
            while let self, !Task.isCancelled, let next = self.jobs.first(where: { $0.state == .waiting }) {
                await self.run(next.id)
            }
            self?.runnerFinished()
        }
    }

    private func runnerFinished() {
        runner = nil
        // What went up is in the folder now; only what needs the user stays in view.
        for job in jobs where job.state == .done { remove(job.id) }
        let folders = Set(jobs.map(\.folder))
        knownNames = knownNames.filter { folders.contains($0.key) }
        // A decision made while the last upload ran may have queued more.
        startRunner()
    }

    private func run(_ id: UUID) async {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = .uploading(nil)
        let job = jobs[index]
        let service = service
        let report: @Sendable (TransferProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.progressed(id, progress) }
        }
        let task = Task {
            try await service.upload(
                fileAt: job.staged.url,
                to: FilePaths.join(job.folder, job.name),
                overwrite: job.overwrite,
                progress: report
            )
        }
        current = (id, task)
        let outcome: Result<FileEntry, any Error>
        do {
            outcome = .success(try await task.value)
        } catch {
            outcome = .failure(error)
        }
        current = nil
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        switch outcome {
        case .success:
            jobs[index].state = .done
            jobs[index].staged.remove()
            onFolderChanged?(job.folder)
        case let .failure(error):
            if error is CancellationError {
                remove(id)
            } else if let error = error as? FilesError, error == .exists {
                jobs[index].state = .needsDecision
            } else {
                jobs[index].state = .failed(FilesErrorText.describe(error))
            }
        }
    }

    private func progressed(_ id: UUID, _ progress: TransferProgress) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), case let .uploading(before) = jobs[index].state else { return }
        // The byte counter ticks far faster than a bar can show.
        if let new = progress.fraction, let old = before?.fraction, new - old < 0.01 { return }
        jobs[index].state = .uploading(progress)
    }
}

/// User-facing words for what went wrong in the file browser.
nonisolated enum FilesErrorText {
    static func describe(_ error: any Error) -> String {
        guard let error = error as? FilesError else {
            if let error = error as? UploadStagingError { return error.localizedDescription }
            if let error = error as? AttachmentLoadFailure { return error.localizedDescription }
            // The server or the proxy in front of it refused this one request (the account itself is fine).
            if case let DashboardError.http(status, detail) = error, detail == nil,
               status == 401 || status == 403 || (300..<400).contains(status) {
                return "Couldn't open the file. The server didn't accept the request."
            }
            return ErrorText.describe(error, subject: "file")
        }
        switch error {
        case .unavailable: return "This Hermes server doesn't offer file browsing."
        case .notFound: return "That file or folder no longer exists."
        case .notADirectory: return "That isn't a folder."
        case .notAFile: return "That is a folder."
        case let .denied(detail): return detail.map { "Hermes refused: \($0)." } ?? "Hermes won't let you open that."
        case .outsideRoot: return "That is outside the folders this server shares."
        case .tooLarge: return "That file is larger than the 100 MB the server allows."
        case .exists: return "A file with that name already exists."
        case let .busy(detail): return detail
        case let .invalidPath(detail): return detail
        }
    }
}
