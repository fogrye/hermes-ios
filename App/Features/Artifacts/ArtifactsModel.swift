import Foundation
import HermesChat
import HermesCore
import HermesMarkdownUI
import Observation

/// What the artifacts sheet reads from its chat when it needs fresh data: the transcript, the chat's folder, and a cheap
/// stamp that changes whenever the transcript did (a changed stamp means the cached derivation is stale).
struct ArtifactsInput: Sendable {
    struct Stamp: Hashable, Sendable {
        var itemCount: Int
        var lastItemID: String?
        var eventCount: Int
        var folder: String?
        /// Bumped by every change of the chat's transcript (`ChatViewModel.transcriptDidChange`): a refreshed history can
        /// have the same length and last item and still differ.
        var revision = 0
    }

    var items: [TranscriptItem]
    var folder: String?
    var stamp: Stamp
}

/// What a file artifact looks like on the host right now.
struct ArtifactFileState: Equatable {
    var freshness: ArtifactFreshness
    /// The listed file (size, modification time); `nil` when it is not there.
    var entry: FileEntry?
}

/// What an open chat remembers of its artifacts between two openings of the sheet, so a second opening shows the same list
/// in its first frame and updates it silently. Lives on the chat's view model; touched on the main actor only.
@MainActor
final class ArtifactsIndex {
    var stamp: ArtifactsInput.Stamp?
    var set = ArtifactSet()
    var states: [String: ArtifactFileState] = [:]
    var checkedAt: Date?
    /// How the chat's html and svg blocks find the other versions of their page (made once, by `ChatViewModel.canvasResolver`).
    var canvasResolver: CanvasResolver?

    /// The chat's artifacts for `input`: the cached derivation when the chat has not changed since, else derived anew off the
    /// main actor and cached. The sheet and the canvas viewer (which looks up a page's other versions) share it.
    func current(for input: ArtifactsInput) async -> ArtifactSet {
        guard stamp != input.stamp else { return set }
        let derived = await Task.detached(priority: .userInitiated) {
            ArtifactDerivation.derive(items: input.items, cwd: input.folder, parse: MarkdownBlocks.cached)
        }.value
        guard !Task.isCancelled else { return set }
        set = derived
        stamp = input.stamp
        checkedAt = nil
        return derived
    }
}

/// The sheet's state: the chat's artifacts (derived off the main actor, cached on the chat), how they are grouped, whether it
/// shows one turn only, and whether each file is still on the host.
@MainActor
@Observable
final class ArtifactsModel {
    enum Grouping: String, CaseIterable, Identifiable {
        case kind, turn

        var id: String { rawValue }
        var title: String { self == .kind ? "By Kind" : "By Turn" }
    }

    /// One row of the list: an artifact, and the turn whose events the row describes (`nil`: all of them).
    struct Row: Identifiable, Hashable {
        var artifact: Artifact
        var turn: Int?

        var id: String { "\(turn.map(String.init) ?? "-")/\(artifact.id)" }
    }

    struct Section: Identifiable, Hashable {
        var id: String
        var title: String?
        var rows: [Row]
    }

    private(set) var set: ArtifactSet
    private(set) var states: [String: ArtifactFileState]
    /// The derivation has run (or came from the chat's cache): an empty list is then really empty.
    private(set) var isLoaded: Bool
    /// Only the artifacts of this turn, `nil` for all of them.
    var turnFilter: Int?
    var grouping: Grouping {
        didSet { if grouping != oldValue { defaults.set(grouping.rawValue, forKey: Self.groupingKey) } }
    }

    @ObservationIgnored private let index: ArtifactsIndex
    @ObservationIgnored private let input: @MainActor () -> ArtifactsInput
    @ObservationIgnored private let files: FilesStore?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    /// The latest check of the files; each one starts when the one before it ended.
    @ObservationIgnored private var check: Task<Void, Never>?
    /// The derivation of the index that `set` is (so a derivation made elsewhere is taken over).
    @ObservationIgnored private var shownStamp: ArtifactsInput.Stamp?
    /// The one file this model is for when it backs the viewer that a link in the chat (or the file browser) opens.
    let focus: Focus?

    nonisolated static let groupingKey = "artifacts.grouping"
    /// A check of the files younger than this is not repeated when the sheet comes back.
    nonisolated static let checkInterval: TimeInterval = 10
    /// Folders listed at once.
    nonisolated static let checkConcurrency = 3
    /// The file a viewer shows. `artifact` is the chat's own when `isListed`, else a page built for a plain file; `local` is
    /// the device's copy of a file that has no host path yet (an attachment just sent).
    struct Focus: Equatable {
        var artifact: Artifact
        var isListed: Bool
        var local: URL?
        /// The file as the folder listing the viewer was opened from has it (size and time known in the first frame).
        var entry: FileEntry?
    }

    init(
        index: ArtifactsIndex,
        turn: Int? = nil,
        files: FilesStore?,
        focus: Focus? = nil,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        input: @escaping @MainActor () -> ArtifactsInput
    ) {
        self.index = index
        self.files = files
        self.focus = focus
        self.defaults = defaults
        self.now = now
        self.input = input
        turnFilter = turn
        set = index.set
        shownStamp = index.stamp
        var known = index.states
        if let focus, let entry = focus.entry { known[focus.artifact.id] = ArtifactFileState(freshness: .unknown, entry: entry) }
        states = known
        isLoaded = index.stamp != nil
        grouping = defaults.string(forKey: Self.groupingKey).flatMap(Grouping.init(rawValue:)) ?? .kind
    }

    // MARK: Reading

    var isEmpty: Bool { visibleArtifacts.isEmpty }

    /// The artifacts the list shows (all, or one turn's).
    var visibleArtifacts: [Artifact] {
        turnFilter.map { set.artifacts(inTurn: $0) } ?? set.artifacts
    }

    /// The title of a turn-filtered list.
    var turnTitle: String? {
        guard let turn = turnFilter else { return nil }
        return set.turns[turn]?.title
    }

    func artifact(id: String) -> Artifact? {
        set.artifact(id: id) ?? focus.flatMap { $0.artifact.id == id ? $0.artifact : nil }
    }

    func state(of artifact: Artifact) -> ArtifactFileState? { states[artifact.id] }

    /// The device's copy of a file that has no host path yet (an attachment just sent), by artifact.
    func localFile(of artifact: Artifact) -> URL? {
        focus.flatMap { $0.artifact.id == artifact.id ? $0.local : nil }
    }

    /// The list: by kind in the fixed section order, or by turn (newest first, each row describing what that turn did).
    var sections: [Section] {
        let artifacts = visibleArtifacts
        if turnFilter != nil {
            return artifacts.isEmpty ? [] : [Section(id: "turn", title: nil, rows: artifacts.map { Row(artifact: $0, turn: turnFilter) })]
        }
        switch grouping {
        case .kind:
            return ArtifactKind.allCases.compactMap { kind in
                let rows = artifacts.filter { $0.kind == kind }.map { Row(artifact: $0, turn: nil) }
                return rows.isEmpty ? nil : Section(id: kind.rawValue, title: kind.sectionTitle, rows: rows)
            }
        case .turn:
            return set.turnsWithArtifacts.compactMap { turn in
                let rows = artifacts.filter { $0.events.contains { $0.turn == turn.index } }.map { Row(artifact: $0, turn: turn.index) }
                return rows.isEmpty ? nil : Section(id: "turn-\(turn.index)", title: turn.title.isEmpty ? "Earlier" : turn.title, rows: rows)
            }
        }
    }

    // MARK: Loading

    /// Derives the artifacts when the chat changed since the last derivation, then checks the files. Safe to call whenever the
    /// sheet appears or the chat's turn ends: an unchanged chat costs a comparison.
    func refresh() async {
        let derived = await index.current(for: input())
        guard !Task.isCancelled else { return }
        // The canvas viewer may have derived since this model took the index's set.
        if shownStamp != index.stamp {
            set = derived
            shownStamp = index.stamp
        }
        isLoaded = true
        await checkFiles()
    }

    /// Asks the host which of the files are still there and unchanged, one folder listing for every folder that holds some.
    func checkFiles() async {
        // A check already on its way is waited for, not relied on: the sheet's task restarts when the turn ends, and the answer
        // of the cancelled task's check is thrown away.
        let earlier = check
        let next = Task {
            await earlier?.value
            await askHost()
        }
        check = next
        await withTaskCancellationHandler { await next.value } onCancel: { next.cancel() }
    }

    private func askHost() async {
        guard let files, !Task.isCancelled else { return }
        // A viewer checks its own file every time it opens: one folder, and the answer is wanted fresh.
        if focus == nil, let checked = index.checkedAt, now().timeIntervalSince(checked) < Self.checkInterval { return }
        let wanted = focus.map { $0.local == nil ? [$0.artifact] : [] } ?? set.artifacts.filter { $0.path != nil }
        guard wanted.allSatisfy({ $0.path != nil }) else { return }
        let byFolder = Dictionary(grouping: wanted) { FilePaths.parent(of: $0.path ?? "") ?? "/" }
        var found: [String: ArtifactFileState] = [:]
        let folders = Array(byFolder.keys.sorted().prefix(40))
        var next = 0
        await withTaskGroup(of: (String, FileListing?, Bool).self) { group in
            func start() {
                guard next < folders.count else { return }
                let folder = folders[next]
                next += 1
                group.addTask {
                    do {
                        return (folder, try await files.list(path: folder), false)
                    } catch let error as FilesError where error == .notFound || error == .notADirectory {
                        return (folder, nil, true)
                    } catch {
                        return (folder, nil, false)
                    }
                }
            }
            for _ in 0..<Self.checkConcurrency { start() }
            for await (folder, listing, isGone) in group {
                start()
                for artifact in byFolder[folder] ?? [] {
                    if let listing {
                        let name = FilePaths.name(of: artifact.path ?? "")
                        let entry = listing.entries.first { $0.name == name && !$0.isDirectory }
                        found[artifact.id] = ArtifactFileState(freshness: ArtifactFreshness.evaluate(artifact, entry: entry), entry: entry)
                    } else if isGone {
                        found[artifact.id] = ArtifactFileState(freshness: ArtifactFreshness.evaluate(artifact, entry: nil), entry: nil)
                    }
                }
            }
        }
        guard !Task.isCancelled else { return }
        // A folder that could not be asked keeps the last answer: only what was answered replaces it.
        var merged = index.states.filter { set.artifact(id: $0.key) != nil }
        for (id, state) in found { merged[id] = state }
        if focus == nil {
            index.states = merged
            index.checkedAt = now()
        } else if let focus, focus.isListed {
            index.states = merged
        } else if let focus, let state = found[focus.artifact.id] {
            // A plain file's state belongs to this viewer only: the chat's list does not hold it.
            merged[focus.artifact.id] = state
        }
        if merged != states { states = merged }
    }
}

extension ArtifactKind {
    var sectionTitle: String {
        switch self {
        case .file: "Files"
        case .page: "Canvases"
        case .media: "Media"
        case .code: "Code"
        case .attachment: "Attachments"
        }
    }
}
