// swiftlint:disable line_length - scripted fixtures and expectations spell out whole values
import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// The chats the app keeps between launches: a transcript is written a moment after it was fetched, read back when the next
/// launch opens the chat (or in the background when the session starts), bounded in size and number, dropped when the chat
/// changed, and wiped with the account.
@MainActor
struct TranscriptDiskTests {
    private let server = "https://hermes.example"

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("transcriptdisk-\(UUID().uuidString)", isDirectory: true)
    }

    /// A cache the way a launch makes it: over the server's directory, with its disk copy and previews.
    private func launch(
        _ directory: URL, server: String? = nil, now: @escaping () -> Date = Date.init
    ) -> (cache: TranscriptCache, server: ServerCache) {
        let serverCache = ServerCache(server: server ?? self.server, directory: directory)
        let cache = TranscriptCache(
            persistence: ListSnapshotPersistence(name: "Previews", cache: serverCache), disk: TranscriptDisk(cache: serverCache),
            diskDelay: .milliseconds(1), now: now
        )
        return (cache, serverCache)
    }

    private func key(_ id: String, profile: String? = nil) -> SessionKey { SessionKey(id: id, profile: profile) }

    private func rows(_ count: Int, text: String = "An answer that is a sentence long.") -> [RawMessage] {
        (1...max(1, count)).map { index in
            RawMessage(
                rowID: index, role: index.isMultiple(of: 2) ? .assistant : .user, content: "\(text) \(index)",
                timestamp: Date(timeIntervalSince1970: Double(index))
            )
        }
    }

    /// Stores `rows` and waits until the writer has them on disk.
    private func store(_ cache: TranscriptCache, _ server: ServerCache, _ rows: [RawMessage], for key: SessionKey) async {
        cache.store(rows, for: key)
        cache.flushDisk()
        await server.settled()
    }

    // MARK: The round trip

    @Test("a stored chat is read back by the next launch as the same items, without its rows")
    func roundTrip() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        let history = rows(40)
        await store(first.cache, first.server, history, for: key("s1"))

        let second = launch(directory)
        #expect(second.cache.contains(key("s1")), "the index is read when the session starts")
        let restored = try #require(second.cache.history(for: key("s1")))
        #expect(restored.projection == ProjectedHistory(rows: history))
        #expect(restored.restored)
        #expect(restored.rows.isEmpty, "the rows are not kept: the items are what a chat paints")
    }

    @Test("a stopped reply is still stopped when the next launch reads the chat back, once")
    func stoppedReplySurvivesTheDisk() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        let history = [
            RawMessage(rowID: 1, role: .user, content: "tell me", timestamp: Date(timeIntervalSince1970: 1)),
            RawMessage(rowID: 2, role: .assistant, content: "Once", timestamp: Date(timeIntervalSince1970: 2), interrupted: true),
            RawMessage(rowID: 3, role: .user, content: "next", timestamp: Date(timeIntervalSince1970: 3)),
            RawMessage(rowID: 4, role: .assistant, content: "Sure.", timestamp: Date(timeIntervalSince1970: 4)),
        ]
        await store(first.cache, first.server, history, for: key("s1"))

        let restored = try #require(launch(directory).cache.history(for: key("s1")))
        let stopped = restored.projection.items.compactMap { item -> String? in
            if case let .assistant(message) = item, message.isStopped { message.id } else { nil }
        }
        #expect(stopped == ["row-2"])
    }

    @Test("a chat opened from the disk is projected again from the server's rows, even when they are the same ones")
    func restoredCopyIsNeverTakenForEqualRows() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        await store(first.cache, first.server, rows(6), for: key("s1"))
        let stored = try #require(launch(directory).cache.history(for: key("s1")))
        let projection = await HistoryProjector.project([], reusing: stored)
        #expect(projection.items.isEmpty, "an emptied chat is not shown with the items of its old copy")
    }

    @Test("the profile is part of the file: the same id in two agents is two chats")
    func perProfile() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        await store(first.cache, first.server, rows(2, text: "default"), for: key("s1"))
        await store(first.cache, first.server, rows(4, text: "scout"), for: key("s1", profile: "scout"))
        let second = launch(directory)
        #expect(try #require(second.cache.history(for: key("s1"))).projection.items.count == 2)
        #expect(try #require(second.cache.history(for: key("s1", profile: "scout"))).projection.items.count == 4)
    }

    @Test("what is stored for one server is never read for another")
    func perServer() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mine = launch(directory)
        await store(mine.cache, mine.server, rows(4), for: key("s1"))
        let other = launch(directory, server: "https://other.example")
        #expect(!other.cache.contains(key("s1")))
        #expect(other.cache.history(for: key("s1")) == nil)
    }

    @Test("a refresh that brings the same rows writes nothing")
    func unchangedRefreshWritesNothing() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        let history = rows(10)
        await store(session.cache, session.server, history, for: key("s1"))
        let file = try #require(session.server.url("Transcripts/\(TranscriptDisk.file(for: key("s1")))"))
        let written = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)

        try await Task.sleep(for: .milliseconds(30))
        await store(session.cache, session.server, history, for: key("s1"))
        let after = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        #expect(after == written, "the file was written again for the same items")

        // After a relaunch the memory copy is the restored one: the server's rows, equal to it, still write nothing.
        let next = launch(directory)
        _ = next.cache.history(for: key("s1"))
        try await Task.sleep(for: .milliseconds(30))
        await store(next.cache, next.server, history, for: key("s1"))
        let relaunched = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        #expect(relaunched == written)

        await store(next.cache, next.server, history + rows(12), for: key("s1"))
        let changed = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        #expect(changed > written, "new rows are written")
    }

    @Test("writes are coalesced and made off the main actor")
    func coalescedAndOffMain() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        let before = session.server.writesIssued
        for index in 0..<10 { session.cache.store(rows(index + 2), for: key("s1")) }
        #expect(session.server.writesIssued == before, "nothing is written while the changes keep coming")
        #expect(await eventually { session.server.writesIssued > before })
        await session.server.settled()
        #expect(session.server.writesIssued - before <= 4, "one file, the index and the bound, not one write per change")
        #expect(launch(directory).cache.history(for: key("s1"))?.projection.items.count == 11, "the newest copy won")
    }

    // MARK: Versions and damage

    @Test("a file of another version, or one that does not decode, reads as a missing one and goes")
    func versionsAndDamage() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        await store(first.cache, first.server, rows(6), for: key("old"))
        await store(first.cache, first.server, rows(6), for: key("broken"))
        await store(first.cache, first.server, rows(6), for: key("fine"))

        func path(_ id: String) throws -> URL {
            try #require(first.server.url("Transcripts/\(TranscriptDisk.file(for: key(id)))"))
        }
        let future = TranscriptFile(version: TranscriptDisk.version + 1, profile: "", id: "old", items: [])
        try JSONEncoder().encode(future).write(to: path("old"))
        try Data("{ not json".utf8).write(to: path("broken"))

        let second = launch(directory)
        #expect(second.cache.history(for: key("old")) == nil)
        #expect(second.cache.history(for: key("broken")) == nil)
        #expect(!second.cache.contains(key("old")) && !second.cache.contains(key("broken")), "the entries are dropped with them")
        #expect(second.cache.history(for: key("fine")) != nil, "the others are untouched")
    }

    @Test("a file that holds another chat than the index says is not shown")
    func wrongChat() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        await store(first.cache, first.server, rows(6), for: key("a"))
        await store(first.cache, first.server, rows(8), for: key("b"))
        let url = try #require(first.server.url("Transcripts/\(TranscriptDisk.file(for: key("a")))"))
        try FileManager.default.removeItem(at: url)
        let other = try #require(first.server.url("Transcripts/\(TranscriptDisk.file(for: key("b")))"))
        try FileManager.default.copyItem(at: other, to: url)
        #expect(launch(directory).cache.history(for: key("a")) == nil)
    }

    @Test("an index of another version is ignored, and the files nothing refers to are swept")
    func indexVersionAndSweep() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        await store(first.cache, first.server, rows(6), for: key("s1"))
        let index = ListSnapshotPersistence<TranscriptIndex>(name: TranscriptDisk.indexName, cache: first.server)
        let stored = try #require(index.load())
        await index.save(TranscriptIndex(version: TranscriptDisk.version + 1, entries: stored.entries)).value

        let second = launch(directory)
        #expect(!second.cache.contains(key("s1")))
        await second.server.settled()
        let folder = try #require(second.server.url(TranscriptDisk.folder))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty != false, "the orphan was deleted")
    }

    // MARK: Bounds

    @Test("only the newest items of a long chat are kept, and fewer when the file would be too big")
    func perChatBound() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        await store(session.cache, session.server, rows(TranscriptDisk.maxItems + 200), for: key("long"))
        let restored = try #require(launch(directory).cache.history(for: key("long")))
        #expect(restored.projection.items.count == TranscriptDisk.maxItems)
        #expect(restored.projection.items.last?.id == "row-\(TranscriptDisk.maxItems + 200)", "the end is what stays")

        // Rows of 30 KB each: the byte bound cuts before the item bound does.
        let heavy = rows(200, text: String(repeating: "x", count: 30_000))
        await store(session.cache, session.server, heavy, for: key("heavy"))
        let file = try #require(session.server.url("Transcripts/\(TranscriptDisk.file(for: key("heavy")))"))
        let size = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        #expect(size <= TranscriptDisk.maxChatBytes)
        let kept = try #require(launch(directory).cache.history(for: key("heavy"))).projection.items
        #expect(kept.count >= TranscriptDisk.minItems && kept.count < 200)
        #expect(kept.last?.id == "row-200")
    }

    @Test("the chats opened last stay, the rest go, and pinned chats stay beyond the bound")
    func evictsByOpenTime() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: 1_000)
        let session = launch(directory) { clock }
        let total = TranscriptDisk.maxChats + 6
        for index in 0..<total {
            clock = clock.addingTimeInterval(1)
            session.cache.store(rows(2), for: key("c\(index)"))
        }
        // c0 is the oldest; pin it and c1. Reading c2 makes it the newest.
        session.cache.sessionsListed([
            SessionSummary(id: "c0", pinned: true), SessionSummary(id: "c1", pinned: true),
        ])
        clock = clock.addingTimeInterval(1)
        _ = session.cache.history(for: key("c2"))
        session.cache.flushDisk()
        await session.server.settled()

        let next = launch(directory)
        let kept = (0..<total).filter { next.cache.contains(key("c\($0)")) }
        #expect(kept.count == TranscriptDisk.maxChats + 2, "fifty chats and the two pinned ones")
        #expect(next.cache.contains(key("c0")) && next.cache.contains(key("c1")), "pinned chats stay")
        #expect(next.cache.contains(key("c2")), "a chat that was opened last is the newest")
        #expect(!next.cache.contains(key("c3")) && !next.cache.contains(key("c4")), "the least recently opened go")
        #expect(next.cache.contains(key("c\(total - 1)")))
        let folder = try #require(next.server.url(TranscriptDisk.folder))
        #expect((try FileManager.default.contentsOfDirectory(atPath: folder.path)).count == TranscriptDisk.maxChats + 2, "the files went too")
    }

    @Test("over the byte cap the least recently opened files go first, the pinned last")
    func byteCap() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        let disk = TranscriptDisk(cache: session.server)
        let big = rows(40, text: String(repeating: "y", count: 2_000))
        for id in ["a", "b", "c"] { disk.write(ProjectedHistory(rows: big).items, for: key(id), file: TranscriptDisk.file(for: key(id))) }
        await session.server.settled()
        let files = ["a", "b", "c"].map { TranscriptDisk.file(for: key($0)) }
        let first = try #require(session.server.url("Transcripts/\(files[0])"))
        let size = try #require(try FileManager.default.attributesOfItem(atPath: first.path)[.size] as? Int)
        await disk.prune(order: files, limit: size * 2 + size / 2).value
        let present = files.map { FileManager.default.fileExists(atPath: session.server.url("Transcripts/\($0)")?.path ?? "") }
        #expect(present == [false, true, true], "the one first in the order went, once the rest fit")
    }

    // MARK: Staleness

    @Test("a chat the list reports as changed leaves the disk with the memory copy")
    func changedChatIsDropped() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        let before = SessionSummary(id: "s1", messageCount: 2, lastActive: Date(timeIntervalSince1970: 10))
        session.cache.sessionsListed([before])
        await store(session.cache, session.server, rows(2), for: key("s1"))
        await store(session.cache, session.server, rows(2), for: key("s2"))

        // The next launch learns the chat's stamp from the disk copy, before any list is fetched.
        let next = launch(directory)
        let changed = next.cache.sessionsListed([
            SessionSummary(id: "s1", messageCount: 4, lastActive: Date(timeIntervalSince1970: 20)),
            SessionSummary(id: "s2"),
        ])
        #expect(changed == [key("s1")])
        #expect(next.cache.history(for: key("s1")) == nil)
        #expect(next.cache.contains(key("s2")))
        next.cache.flushDisk()
        await next.server.settled()
        #expect(!launch(directory).cache.contains(key("s1")), "the file is gone, not just the memory copy")
    }

    @Test("removing a chat, an agent's chats or a stale copy removes the files")
    func removals() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        await store(session.cache, session.server, rows(2), for: key("a"))
        await store(session.cache, session.server, rows(2), for: key("b", profile: "scout"))
        await store(session.cache, session.server, rows(2), for: key("c"))
        session.cache.remove(key("a"))
        session.cache.remove(profile: "scout")
        session.cache.flushDisk()
        await session.server.settled()
        let next = launch(directory)
        #expect(!next.cache.contains(key("a")) && !next.cache.contains(key("b", profile: "scout")))
        #expect(next.cache.contains(key("c")))
    }

    // MARK: Sign-out and Clear

    @Test("signing out wipes the transcripts with the server's directory, and nothing is written afterwards")
    func wipe() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        await store(session.cache, session.server, rows(6), for: key("s1"))
        session.cache.store(rows(8), for: key("s2"))  // still waiting for its write

        session.cache.removeAll()
        await session.server.wipe()
        session.cache.store(rows(8), for: key("s3"))
        session.cache.flushDisk()
        await session.server.settled()

        #expect(session.server.directory.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
        let next = launch(directory)
        #expect(!next.cache.contains(key("s1")) && !next.cache.contains(key("s2")) && !next.cache.contains(key("s3")))
    }

    @Test("Clear removes every transcript, keeps the rest of the server's cache and the lists' previews, and stops the prefetch")
    func clear() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = launch(directory)
        let list = ListSnapshotPersistence<[String]>(name: "Chats", cache: session.server)
        await list.save(["row"]).value
        await store(session.cache, session.server, rows(30), for: key("s1"))
        let used = await session.cache.storedBytes()
        #expect(used > 0)
        #expect(!session.cache.isPrefetchSuspended)

        await session.cache.clear()
        #expect(await session.cache.storedBytes() == 0)
        #expect(session.cache.history(for: key("s1")) == nil && !session.cache.contains(key("s1")))
        #expect(session.cache.isPrefetchSuspended)
        #expect(list.load() == ["row"], "the lists are not what Clear is for")
        #expect(session.cache.previews.preview(for: key("s1")) != nil, "nor the previews the rows quote")
        #expect(!launch(directory).cache.contains(key("s1")))

        // A chat opened afterwards is stored as ever.
        await store(session.cache, session.server, rows(3), for: key("s2"))
        #expect(launch(directory).cache.contains(key("s2")))
    }

    // MARK: Reading back

    @Test("the chats opened last are read into memory in the background, and an unread chat is read when it is opened")
    func preload() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: 1_000)
        let first = launch(directory) { clock }
        for index in 0..<4 {
            clock = clock.addingTimeInterval(1)
            await store(first.cache, first.server, rows(3), for: key("c\(index)"))
        }
        // A cache that holds two chats: the preload reads the two opened last.
        let serverCache = ServerCache(server: server, directory: directory)
        let cache = TranscriptCache(capacity: 2, disk: TranscriptDisk(cache: serverCache))
        cache.preload()
        #expect(await eventually { cache.isInMemory(key("c3")) && cache.isInMemory(key("c2")) })
        #expect(!cache.isInMemory(key("c0")))
        #expect(cache.history(for: key("c0")) != nil, "an unread chat is read from its file when it is opened")
    }

    @Test("a chat that is opened before the preload reached it is the newest, not the oldest")
    func preloadKeepsTheOrderOfUse() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var clock = Date(timeIntervalSince1970: 1_000)
        let first = launch(directory) { clock }
        for index in 0..<3 {
            clock = clock.addingTimeInterval(1)
            await store(first.cache, first.server, rows(3), for: key("c\(index)"))
        }
        let cache = TranscriptCache(capacity: 3, disk: TranscriptDisk(cache: ServerCache(server: server, directory: directory)))
        cache.preload()
        #expect(await eventually { cache.isInMemory(key("c0")) && cache.isInMemory(key("c2")) })
        // Capacity 3 and a fourth chat: the one the preload read first (the newest) is not the one that goes.
        cache.store(rows(2), for: key("new"))
        #expect(cache.isInMemory(key("c2")), "the newest is kept")
        #expect(!cache.isInMemory(key("c0")), "the oldest goes")
    }

    // MARK: Steers and transient states

    private let steerHeader = "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; not tool output and not a new delivery when replayed from conversation history]"

    @Test("a steer row survives the round trip as the user's words, steered, and never as the model's marker")
    func steerRowRoundTrip() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        let history = [
            RawMessage(rowID: 1, role: .user, content: "slow work please", timestamp: Date(timeIntervalSince1970: 1)),
            RawMessage(
                rowID: 2, role: .user, content: "\(steerHeader)\nuse banana instead\n[/OUT-OF-BAND USER MESSAGE]",
                timestamp: Date(timeIntervalSince1970: 2), displayKind: "steer"
            ),
            RawMessage(rowID: 3, role: .assistant, content: "Done.", timestamp: Date(timeIntervalSince1970: 3)),
        ]
        await store(first.cache, first.server, history, for: key("s1"))

        let restored = try #require(launch(directory).cache.history(for: key("s1")))
        guard case let .user(steer) = restored.projection.items[1] else {
            Issue.record("a user message was expected")
            return
        }
        #expect(steer.text == "use banana instead")
        #expect(steer.delivery == .steered)
        #expect(steer.id == "row-2")
    }

    @Test("a file never holds a message that is still sending, queued, being taken into a turn or failed")
    func pendingStatesAreNeverWritten() throws {
        func user(_ id: String, _ delivery: UserMessage.Delivery) -> TranscriptItem {
            .user(UserMessage(id: id, text: id, delivery: delivery))
        }
        let items: [TranscriptItem] = [
            user("row-1", .sent), user("row-2", .steered), user("local-3", .sending), user("local-4", .queued),
            user("local-5", .steering), user("local-6", .failed("offline")),
            .assistant(AssistantMessage(id: "row-7", text: "reply")),
        ]
        let data = try #require(TranscriptDisk.encode(items, for: key("s1")))
        let file = try JSONDecoder().decode(TranscriptFile.self, from: data)
        #expect(file.items.map(\.id) == ["row-1", "row-2", "row-7"])
    }

    @Test("a file of an older version, which held the marker text of a steer, is not read")
    func olderFilesAreDropped() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = launch(directory)
        await store(first.cache, first.server, rows(4), for: key("s1"))
        let serverCache = ServerCache(server: server, directory: directory)
        let disk = TranscriptDisk(cache: serverCache)
        let entry = try #require(disk.loadIndex().first)
        let stale = TranscriptFile(version: TranscriptDisk.version - 1, profile: entry.key.profile, id: "s1", items: [])
        let url = try #require(serverCache.url(TranscriptDisk.folder)).appendingPathComponent(entry.file)
        try JSONEncoder().encode(stale).write(to: url)
        #expect(disk.load(entry) == nil)
    }
}
// swiftlint:enable line_length
