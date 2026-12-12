import Foundation
import HermesChat
import HermesCore

/// A cached chat: the rows as the server sent them and their transcript items, projected off the main actor when the
/// copy was fetched, so that opening the chat only merges them. A copy read back from disk (`restored`) holds the items
/// only: it has no rows, so a fetched copy is never taken for equal to it (and its projection is made again, off the main
/// actor, which gives the same items).
nonisolated struct StoredTranscript: Sendable {
    var rows: [RawMessage]
    var projection: ProjectedHistory
    var restored = false

    /// What the memory budget counts: rows, or items for a copy that has none.
    var weight: Int { restored ? projection.items.count : rows.count }
}

/// Stored transcripts of recently seen chats, kept in memory for the signed-in session so that re-opening a chat shows
/// its history in the first frame while the server copy is fetched again in the background (stale-while-revalidate).
/// Keyed by (profile, session id): ids are only unique within one profile. Bounded twice: the least recently used chat
/// is dropped once `capacity` chats or `rowBudget` rows in total are exceeded (the newest chat always stays).
///
/// With a `disk` the cache also outlives the process (`TranscriptDisk`): a stored chat is written a moment after it was
/// fetched (coalesced, by the server's writer, off the main actor), the chats opened last stay on disk (plus pinned ones),
/// the most recent are read back in the background when the session starts, and a chat that is not in memory yet is read
/// from its file when it is opened (one bounded file). The same staleness rule holds for both: a chat the list reports as
/// changed is dropped from memory and disk alike.
@MainActor
final class TranscriptCache {
    /// What the chat list last said about a session; a different answer means the cached copy is out of date.
    private struct Stamp: Equatable {
        var lastActive: Date?
        var messageCount: Int
    }

    let capacity: Int
    let rowBudget: Int
    /// The last message of every stored chat, for the chat list's rows (kept past eviction, see `ChatPreviewStore`).
    let previews: ChatPreviewStore
    private var entries: [SessionKey: StoredTranscript] = [:]
    /// Keys, least recently used first.
    private var order: [SessionKey] = []
    private var stamps: [SessionKey: Stamp] = [:]
    /// The stamp each chat's preview was read at (what gets persisted next to it).
    private var previewStamps: [SessionKey: Stamp] = [:]
    /// Chats whose preview was set by a finished turn and awaits the stamp of the list that follows it.
    private var adopting: Set<SessionKey> = []
    private let persistence: ListSnapshotPersistence<[PersistedPreview]>?
    private var saveTask: Task<Void, Never>?
    private let saveDelay: Duration

    // The disk copy.
    private let disk: TranscriptDisk?
    private let now: () -> Date
    private var diskIndex: [SessionKey: TranscriptIndexEntry] = [:]
    /// Items waiting to be written, per chat (the newest copy wins).
    private var pendingWrites: [SessionKey: [TranscriptItem]] = [:]
    private var indexIsDirty = false
    private var diskTask: Task<Void, Never>?
    private let diskDelay: Duration
    private var preloadTask: Task<Void, Never>?
    /// The reader cleared the cache: nothing is fetched in the background for the rest of the session (a chat that is opened
    /// is stored as ever).
    private(set) var isPrefetchSuspended = false

    /// `persistence` keeps the previews between launches: they are read here, so the first list a launch fetches already
    /// has them, and the stamps they were read at make `sessionsListed` report the chats that changed since. `disk` keeps
    /// the transcripts: its index is read here too.
    init(
        capacity: Int = 20,
        rowBudget: Int = 4_000,
        previews: ChatPreviewStore = ChatPreviewStore(),
        persistence: ListSnapshotPersistence<[PersistedPreview]>? = nil,
        saveDelay: Duration = .seconds(1),
        disk: TranscriptDisk? = nil,
        diskDelay: Duration = .seconds(2),
        now: @escaping () -> Date = Date.init
    ) {
        self.capacity = max(1, capacity)
        self.rowBudget = max(1, rowBudget)
        self.previews = previews
        self.persistence = persistence
        self.saveDelay = saveDelay
        self.disk = disk
        self.diskDelay = diskDelay
        self.now = now
        for saved in persistence?.load() ?? [] {
            let stamp = Stamp(lastActive: saved.lastActive, messageCount: saved.messageCount)
            previews.seed(ChatPreview(text: saved.text, fromUser: saved.fromUser), for: saved.key)
            stamps[saved.key] = stamp
            previewStamps[saved.key] = stamp
        }
        if let disk {
            for entry in disk.loadIndex() {
                diskIndex[entry.key] = entry
                if stamps[entry.key] == nil, let count = entry.messageCount {
                    stamps[entry.key] = Stamp(lastActive: entry.lastActive, messageCount: count)
                }
            }
            disk.sweep(keeping: Set(diskIndex.values.map(\.file)))
        }
        previews.didChange = { [weak self] in self?.persistSoon() }
    }

    func contains(_ key: SessionKey) -> Bool { entries[key] != nil || diskIndex[key] != nil }

    /// Whether the chat is held in memory (`contains` counts the disk copy too).
    func isInMemory(_ key: SessionKey) -> Bool { entries[key] != nil }

    /// How many chats are on disk.
    var storedCount: Int { diskIndex.count }

    /// The cached copy of `key`; counts as a use (of the disk copy too: what was opened last stays longest). A chat that is
    /// not in memory but on disk is read from its file now.
    func history(for key: SessionKey) -> StoredTranscript? {
        if let stored = entries[key] {
            touch(key)
            noteOpened(key)
            return stored
        }
        guard let disk, let entry = diskIndex[key] else { return nil }
        // A copy that is still waiting for its write is the newest one (it was pushed out of memory meanwhile).
        guard let items = pendingWrites[key] ?? disk.load(entry) else {
            dropFromDisk(key)
            return nil
        }
        let stored = StoredTranscript(rows: [], projection: ProjectedHistory(items: items), restored: true)
        insert(stored, for: key, leastRecent: false)
        noteOpened(key)
        return stored
    }

    func store(_ rows: [RawMessage], projection: ProjectedHistory, for key: SessionKey) {
        let previous = entries[key]
        insert(StoredTranscript(rows: rows, projection: projection), for: key, leastRecent: false)
        previewStamps[key] = stamps[key]
        previews.set(ChatPreview.lastMessage(in: projection.items), for: key)
        persistSoon()
        noteStored(projection, previous: previous, for: key)
    }

    private func insert(_ stored: StoredTranscript, for key: SessionKey, leastRecent: Bool) {
        entries[key] = stored
        if leastRecent {
            order.removeAll { $0 == key }
            order.insert(key, at: 0)
        } else {
            touch(key)
        }
        var total = entries.values.reduce(0) { $0 + $1.weight }
        while order.count > 1, order.count > capacity || total > rowBudget {
            let evicted = order.removeFirst()
            total -= entries.removeValue(forKey: evicted)?.weight ?? 0
        }
    }

    /// A turn finished in an open chat: its last message is what the chat's row quotes now (before the list is fetched
    /// again, so the row is right when the list comes back into view). The list's next answer for the chat is taken as
    /// the state this preview belongs to instead of dropping it as a change.
    func noteLastMessage(_ preview: ChatPreview?, for key: SessionKey) {
        guard let preview else { return }
        previewStamps[key] = nil
        adopting.insert(key)
        previews.set(preview, for: key)
    }

    func remove(_ key: SessionKey) {
        entries[key] = nil
        order.removeAll { $0 == key }
        dropFromDisk(key)
    }

    /// The agent is gone: nothing of its chats is kept.
    func remove(profile: String) {
        let scope = ProfileScope.normalized(profile) ?? ""
        let doomed = Set(order.filter { $0.profile == scope } + diskIndex.keys.filter { $0.profile == scope })
        doomed.forEach(remove)
        stamps = stamps.filter { $0.key.profile != scope }
        previewStamps = previewStamps.filter { $0.key.profile != scope }
        adopting = adopting.filter { $0.profile != scope }
        previews.remove(profile: profile)
    }

    /// The session ended: nothing is kept, in memory or on disk.
    func removeAll() {
        entries.removeAll()
        order.removeAll()
        stamps.removeAll()
        previewStamps.removeAll()
        adopting.removeAll()
        previews.removeAll()  // notifies `didChange`, which schedules a save of nothing: cancelled next
        saveTask?.cancel()
        saveTask = nil
        persistence?.erase()
        forgetDisk()
    }

    /// The reader clears the cache (Settings): every stored transcript goes, in memory and on disk. The list's previews, the
    /// stamps and everything else stay, and nothing is fetched in the background again until the next launch.
    func clear() async {
        entries.removeAll()
        order.removeAll()
        isPrefetchSuspended = true
        await forgetDisk()?.value
    }

    /// What the transcripts take on disk (counted off the main actor).
    func storedBytes() async -> Int {
        // What a write that is still waiting will take is not counted: the figure is for what the reader can clear now.
        await disk?.size() ?? 0
    }

    /// Drops every file and the index; the task finishes when the writer has removed them.
    @discardableResult
    private func forgetDisk() -> Task<Void, Never>? {
        preloadTask?.cancel()
        preloadTask = nil
        diskTask?.cancel()
        diskTask = nil
        diskIndex.removeAll()
        pendingWrites.removeAll()
        indexIsDirty = false
        return disk?.eraseAll()
    }

    /// Writes the previews (with the stamps they were read at) a moment after the last change. The snapshot is taken on
    /// the main actor; the writer encodes and writes it.
    private func persistSoon() {
        guard let persistence, saveTask == nil else { return }
        saveTask = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled, let self else { return }
            saveTask = nil
            let entries = previews.previews.compactMap { key, preview in
                previewStamps[key].map {
                    PersistedPreview(
                        key: key, text: preview.text, fromUser: preview.fromUser, lastActive: $0.lastActive, messageCount: $0.messageCount
                    )
                }
            }
            persistence.save(PersistedPreview.bounded(entries))
        }
    }

    /// The chat list was fetched: a cached chat whose activity changed since the previous list is dropped, so it is
    /// fetched again instead of opening with an old copy. Returns the chats whose activity changed.
    @discardableResult
    func sessionsListed(_ sessions: [SessionSummary]) -> Set<SessionKey> {
        chatsListed(sessions.map(ListedChat.init))
    }

    /// The Bots list was fetched: an agent's Bot Chat is a hidden session the chat list never reports, so the roster is what
    /// tells its cached copy is out of date (as `sessionsListed` does for the chats the list holds).
    @discardableResult
    func botChatsListed(_ bots: [BotProfile]) -> Set<SessionKey> {
        chatsListed(bots.compactMap(ListedChat.init(botChatOf:)))
    }

    /// What a list reported of one chat: all the cache needs to tell a copy is out of date and whether the chat is pinned.
    nonisolated struct ListedChat: Equatable, Sendable {
        var key: SessionKey
        var lastActive: Date?
        var messageCount: Int
        var pinned: Bool

        init(key: SessionKey, lastActive: Date?, messageCount: Int, pinned: Bool) {
            self.key = key
            self.lastActive = lastActive
            self.messageCount = messageCount
            self.pinned = pinned
        }

        init(_ session: SessionSummary) {
            self.init(key: session.key, lastActive: session.lastActive, messageCount: session.messageCount, pinned: session.pinned)
        }

        /// The agent's Bot Chat as the roster states it: the live session the chat opens (`BotSessionRef.openID`, the
        /// compression tip), under the agent's profile. `nil` for an agent that has none yet.
        init?(botChatOf bot: BotProfile) {
            guard let chat = bot.canonicalSession, !chat.openID.isEmpty else { return nil }
            self.init(
                key: SessionKey(id: chat.openID, profile: bot.name), lastActive: chat.lastActive,
                messageCount: chat.messageCount ?? 0, pinned: bot.meta?.pinned ?? false
            )
        }
    }

    /// A list was fetched: every listed chat's stamp is remembered, a cached copy whose stamp changed is dropped, and a
    /// chat's disk entry follows its pin. Returns the chats whose activity changed.
    @discardableResult
    func chatsListed(_ chats: [ListedChat]) -> Set<SessionKey> {
        var changed: Set<SessionKey> = []
        for chat in chats {
            let key = chat.key
            let stamp = Stamp(lastActive: chat.lastActive, messageCount: chat.messageCount)
            let known = stamps[key]
            stamps[key] = stamp
            let adopted = adopting.remove(key) != nil
            if adopted {
                previewStamps[key] = stamp
                persistSoon()
            }
            if let known, known != stamp {
                remove(key)
                if !adopted { changed.insert(key) }
            }
            if var entry = diskIndex[key], entry.pinned != chat.pinned {
                entry.pinned = chat.pinned
                diskIndex[key] = entry
                indexIsDirty = true
                scheduleDiskFlush()
            }
        }
        return changed
    }

    private func touch(_ key: SessionKey) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    // MARK: Disk

    /// Reads the chats opened last back into memory in the background, newest first, so that opening one is a lookup. Called
    /// once when the session starts; a chat that is opened before its turn is read from its file at once (`history(for:)`).
    func preload() {
        guard let disk, preloadTask == nil else { return }
        let recent = diskIndex.values.sorted { $0.openedAt > $1.openedAt }.prefix(capacity)
        guard !recent.isEmpty else { return }
        preloadTask = Task.detached(priority: .utility) { [weak self, recent = Array(recent)] in
            for entry in recent {
                guard !Task.isCancelled else { return }
                guard let items = disk.load(entry) else { continue }
                await self?.adopt(items, for: entry)
            }
        }
    }

    /// A chat the preload read: it joins memory as the least recently used (the newest was read first, so the order the
    /// preload ran in is the order of use), unless it is there already or was dropped meanwhile.
    private func adopt(_ items: [TranscriptItem], for entry: TranscriptIndexEntry) {
        guard diskIndex[entry.key]?.file == entry.file, entries[entry.key] == nil else { return }
        insert(StoredTranscript(rows: [], projection: ProjectedHistory(items: items), restored: true), for: entry.key, leastRecent: true)
    }

    /// The chat was opened: the disk copy is as recent as the last open.
    private func noteOpened(_ key: SessionKey) {
        guard var entry = diskIndex[key] else { return }
        entry.openedAt = now()
        diskIndex[key] = entry
        indexIsDirty = true
        scheduleDiskFlush()
    }

    /// A transcript was fetched: it is written unless the disk already holds exactly these items (the usual answer of a
    /// refresh, compared with the tail the file keeps when the copy in memory came from it).
    private func noteStored(_ projection: ProjectedHistory, previous: StoredTranscript?, for key: SessionKey) {
        guard disk != nil else { return }
        let stamp = stamps[key]
        var entry = diskIndex[key]
        let unchanged: Bool
        if let previous, entry != nil {
            let kept = previous.projection.items
            unchanged = previous.restored
                ? kept == Array(projection.items.suffix(kept.count))
                : previous.projection == projection
        } else {
            unchanged = false
        }
        if entry == nil {
            entry = TranscriptIndexEntry(
                key: key, file: TranscriptDisk.file(for: key), items: 0, openedAt: now(), pinned: false, lastActive: nil, messageCount: nil
            )
        }
        entry?.lastActive = stamp?.lastActive
        entry?.messageCount = stamp?.messageCount
        if !unchanged {
            entry?.items = min(projection.items.count, TranscriptDisk.maxItems)
            pendingWrites[key] = projection.items
        }
        diskIndex[key] = entry
        indexIsDirty = true
        scheduleDiskFlush()
    }

    /// The chat has no copy on disk any more (it changed, was deleted or does not read).
    private func dropFromDisk(_ key: SessionKey) {
        pendingWrites[key] = nil
        guard let entry = diskIndex.removeValue(forKey: key) else { return }
        disk?.delete(file: entry.file)
        indexIsDirty = true
        scheduleDiskFlush()
    }

    private func scheduleDiskFlush() {
        guard disk != nil, diskTask == nil else { return }
        diskTask = Task { [weak self, diskDelay] in
            try? await Task.sleep(for: diskDelay)
            guard !Task.isCancelled, let self else { return }
            diskTask = nil
            flushDisk()
        }
    }

    /// Writes what changed: the waiting transcripts, the index, and the bound (the chats opened last plus the pinned ones,
    /// then the byte cap on what the writer finds on disk). The items are handed to the writer; it encodes them.
    func flushDisk() {
        guard let disk else { return }
        evictFromDisk()
        diskTask?.cancel()
        diskTask = nil
        let writes = pendingWrites
        pendingWrites = [:]
        for (key, items) in writes {
            guard let entry = diskIndex[key] else { continue }
            disk.write(items, for: key, file: entry.file)
        }
        guard indexIsDirty || !writes.isEmpty else { return }
        indexIsDirty = false
        let listed = diskIndex.values.sorted { $0.openedAt > $1.openedAt }
        disk.saveIndex(listed)
        disk.prune(order: listed.reversed().filter { !$0.pinned }.map(\.file) + listed.reversed().filter(\.pinned).map(\.file))
    }

    /// At most `maxChats` chats that are not pinned (the ones opened last) and `maxPinned` pinned ones stay.
    private func evictFromDisk() {
        let pinned = diskIndex.values.filter(\.pinned).sorted { $0.openedAt > $1.openedAt }
        let keptPinned = pinned.prefix(TranscriptDisk.maxPinned)
        let others = diskIndex.values.filter { !$0.pinned || !keptPinned.contains($0) }.sorted { $0.openedAt > $1.openedAt }
        for entry in others.dropFirst(TranscriptDisk.maxChats) { dropFromDisk(entry.key) }
    }
}
