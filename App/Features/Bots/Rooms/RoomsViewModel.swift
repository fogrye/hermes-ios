import Foundation
import HermesCore
import Observation

/// The group chats of the Bots tab. Rooms have no push on the socket, so the list is polled while it is on screen: a
/// few seconds apart while some room works, slowly otherwise (`LiveRefresh` is built on pushes and does not fit).
@MainActor
@Observable
final class RoomsViewModel {
    /// One row of the list.
    struct Row: Identifiable, Equatable {
        var room: HostedRoom
        /// "Scout: on it" — the newest message with its speaker; `nil` while the room is empty.
        var preview: String?
        var previewDate: Date?
        /// A member asks the user something, or an approval waits for the user.
        var needsYou: Bool
        /// Some member works or is queued.
        var working: Bool

        var id: String { room.roomID }
        var memberCount: Int { room.members.count }
        /// What orders the list: the newest message, else the room's last change.
        var lastActivity: Date? { previewDate ?? room.updatedAt ?? room.createdAt }
    }

    private(set) var rooms: [Row] = [] {
        didSet { if rooms != oldValue { onListChanged?() } }
    }
    private(set) var capabilities: RoomCapabilities?
    private(set) var loadState: LoadState = .idle {
        didSet { if loadState == .loaded, oldValue != .loaded { onListChanged?() } }
    }
    var toast: ToastMessage?

    /// Rooms are hosted here and usable; the Bots tab shows the section only then.
    var capabilitiesAvailable: Bool { capabilities?.isUsable ?? false }
    var needsYouCount: Int { rooms.filter(\.needsYou).count }
    var anyWorking: Bool { rooms.contains(where: \.working) }

    /// The delay before the next poll: quick while some room works (its replies are what the user waits for).
    var pollInterval: Duration { anyWorking ? Self.busyInterval : Self.idleInterval }

    nonisolated static let busyInterval: Duration = .seconds(4)
    nonisolated static let idleInterval: Duration = .seconds(20)
    /// How many events behind the newest one are read per room: the room screen's first window, so opening a room paints
    /// at once from `RoomLogCache`.
    nonisolated static let previewWindow = RoomViewModel.initialWindow

    /// The list changed or finished loading: the share sheet's snapshot follows it (`ShareContextPublisher`).
    @ObservationIgnored var onListChanged: (@MainActor () -> Void)?
    @ObservationIgnored private let service: any RoomServicing
    @ObservationIgnored private let resolver: RoomMemberResolver
    @ObservationIgnored private let sleep: Sleep
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let cache: RoomLogCache?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var fetchesStarted = 0
    @ObservationIgnored private var fetchesApplied = 0
    /// What the log said about a room when it was last read, so a room whose log did not grow is not read again.
    @ObservationIgnored private var summaries: [String: Summary] = [:]

    private struct Summary {
        var latestSeq: Int
        var transcript: RoomTranscript
        var events: [RoomEvent] = []
        var cursor: Int?
    }

    init(
        service: any RoomServicing,
        resolver: RoomMemberResolver = RoomMemberResolver(bots: nil),
        sleep: @escaping Sleep = Sleeper.real,
        now: @escaping @Sendable () -> Date = Date.init,
        cache: RoomLogCache? = nil
    ) {
        self.service = service
        self.resolver = resolver
        self.sleep = sleep
        self.now = now
        self.cache = cache
    }

    // MARK: Loading

    /// First load; later calls do nothing.
    func loadIfNeeded() async {
        guard loadState == .idle else { return }
        loadState = .loading
        await load(report: false)
    }

    /// Pull to refresh.
    func refresh() async {
        if loadState == .idle || loadState.isFailed { loadState = .loading }
        await load(report: true)
    }

    /// Keeps the list fresh while the Bots tab is on screen; `stop()` ends it.
    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await loadIfNeededOrRefreshSilently()
                do { try await sleep(pollInterval) } catch { return }
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func loadIfNeededOrRefreshSilently() async {
        if loadState == .idle {
            await loadIfNeeded()
        } else if loadState != .loading {
            await load(report: false)
        }
    }

    private func load(report: Bool) async {
        fetchesStarted += 1
        let ticket = fetchesStarted
        do {
            let capabilities = try await probeCapabilities()
            guard ticket > fetchesApplied else { return }
            self.capabilities = capabilities
            guard capabilities.isUsable else {
                fetchesApplied = ticket
                rooms = []
                loadState = .loaded
                return
            }
            let listed = try await service.listRooms().filter { $0.disbandedAt == nil }
            let rows = await rows(for: listed)
            guard ticket > fetchesApplied else { return }
            fetchesApplied = ticket
            rooms = rows.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
            let live = Set(listed.map(\.roomID))
            summaries = summaries.filter { live.contains($0.key) }
            loadState = .loaded
        } catch is CancellationError {
            if loadState == .loading { loadState = .idle }
        } catch {
            if loadState != .loaded { loadState = rooms.isEmpty ? .failed("Couldn't load group chats") : .loaded }
            if report { toast = .error(ErrorText.describe(error, subject: "group chat")) }
        }
    }

    /// A gateway that does not know `groups.*` (an RPC error) hosts no rooms; any other failure is a failed load.
    private func probeCapabilities() async throws -> RoomCapabilities {
        do {
            return try await service.roomCapabilities()
        } catch GatewayError.rpc {
            return RoomCapabilities()
        }
    }

    /// One row per room: its driver (working, waiting for approvals) and, when its log grew, the tail of the log.
    private func rows(for listed: [HostedRoom]) async -> [Row] {
        let known = summaries
        let service = service
        let results = await withTaskGroup(of: (HostedRoom, RoomState?, Summary?).self) { group in
            for room in listed {
                group.addTask {
                    let state = try? await service.roomState(id: room.roomID)
                    let current = state?.room ?? room
                    let latest = current.latestSeq ?? room.latestSeq ?? 0
                    let cached = known[room.roomID]
                    if let cached, cached.latestSeq == latest { return (current, state, cached) }
                    // A room already read costs only what it gained since; a room seen the first time, its newest window.
                    let base = cached.flatMap { $0.cursor != nil && latest > $0.latestSeq ? $0 : nil }
                    var since = base?.cursor ?? max(0, latest - Self.previewWindow)
                    var events = base?.events ?? []
                    do {
                        while true {
                            let page = try await service.roomLog(id: room.roomID, since: since, limit: nil)
                            let newest = events.last?.seq ?? 0
                            events.append(contentsOf: page.events.filter { $0.seq > newest })
                            since = max(since, page.cursor, page.events.last?.seq ?? 0)
                            if !page.hasMore || page.events.isEmpty { break }
                        }
                    } catch {
                        return (current, state, cached)
                    }
                    if events.count > Self.previewWindow { events.removeFirst(events.count - Self.previewWindow) }
                    return (current, state, Summary(
                        latestSeq: latest, transcript: RoomTranscript(events: events), events: events, cursor: since
                    ))
                }
            }
            var all: [(HostedRoom, RoomState?, Summary?)] = []
            for await result in group { all.append(result) }
            return all
        }
        var rows: [Row] = []
        for (room, state, summary) in results {
            if let summary {
                summaries[room.roomID] = summary
                if let cursor = summary.cursor, cursor > (cache?.entry(for: room.roomID)?.cursor ?? -1) {
                    cache?.store(summary.events, cursor: cursor, for: room.roomID)
                }
            }
            let transcript = summary?.transcript
            let driver = state?.driver
            rows.append(Row(
                room: room,
                preview: transcript?.lastMessage.map { preview(of: $0, in: room) },
                previewDate: transcript?.lastMessage?.date,
                needsYou: (transcript?.needsYou ?? false) || !(driver?.approvals.isEmpty ?? true),
                working: driver?.isActive ?? false
            ))
        }
        return rows
    }

    private func preview(of message: RoomMessagePreview, in room: HostedRoom) -> String {
        let line = message.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? message.text
        guard let memberID = message.memberID else { return "You: \(line)" }
        guard let member = room.member(id: memberID) else { return line }
        return "\(resolver.title(for: member)): \(line)"
    }

    // MARK: Changes made elsewhere on screen

    /// A change made here is newer than any fetch that started before it: such a fetch's answer is dropped when it lands
    /// (it would put the room back, or take the new name away, until the next poll).
    private func supersedeRunningFetches() {
        fetchesApplied = fetchesStarted
        if loadState == .loading { loadState = rooms.isEmpty ? .idle : .loaded }
    }

    /// A room was created: it shows at once, before the next poll.
    func add(_ room: HostedRoom) {
        guard !rooms.contains(where: { $0.id == room.roomID }) else { return }
        rooms.insert(Row(room: room, preview: nil, previewDate: nil, needsYou: false, working: false), at: 0)
        supersedeRunningFetches()
        if loadState == .idle { loadState = .loaded }
    }

    /// A room was disbanded: it goes at once.
    func remove(roomID: String) {
        rooms.removeAll { $0.id == roomID }
        summaries[roomID] = nil
        cache?.remove(roomID: roomID)
        supersedeRunningFetches()
    }

    /// A room was renamed.
    func rename(roomID: String, to name: String) {
        guard let index = rooms.firstIndex(where: { $0.id == roomID }) else { return }
        rooms[index].room.name = name
        supersedeRunningFetches()
    }
}
