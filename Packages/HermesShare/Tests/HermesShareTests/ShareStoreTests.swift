import Foundation
import Testing
@testable import HermesShare

/// A throwaway App Group folder.
struct TestContainer {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-share-\(UUID().uuidString)", isDirectory: true)
    var container: ShareContainer { ShareContainer(root: root) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite("Share hand-off store")
struct ShareStoreTests {
    private func manifest(
        id: String = UUID().uuidString,
        created: Date = Date(timeIntervalSince1970: 1_000),
        destination: ShareDestination = .init()
    ) -> ShareImport {
        ShareImport(
            id: id, createdAt: created, destination: destination, text: "Look at this",
            attachments: [
                ShareAttachment(filename: "a.pdf", storedName: "1/a.pdf", typeIdentifier: "com.adobe.pdf", size: 3, isImage: false),
            ],
            autoSend: false
        )
    }

    private func stage(_ store: ShareImportStore, _ manifest: ShareImport) throws {
        let directory = try store.beginStaging(id: manifest.id)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("1"), withIntermediateDirectories: true)
        try Data("pdf".utf8).write(to: directory.appendingPathComponent("1/a.pdf"))
        try store.commit(manifest)
    }

    @Test func aStagedShareIsInvisibleUntilCommitted() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let item = manifest()
        _ = try store.beginStaging(id: item.id)
        #expect(store.pending().isEmpty)
        try store.commit(item)
        #expect(store.pending() == [item])
    }

    @Test func claimingMovesTheShareAndOnlyOneCallerGetsIt() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let item = manifest(destination: .init(profile: "ops", sessionID: "s1"))
        try stage(store, item)

        let claimed = try #require(store.claim(id: item.id))
        #expect(claimed.manifest == item)
        #expect(FileManager.default.fileExists(atPath: claimed.url(of: item.attachments[0]).path))
        #expect(store.pending().isEmpty)
        #expect(store.claim(id: item.id) == nil)

        store.finish(id: item.id)
        #expect(!FileManager.default.fileExists(atPath: claimed.directory.path))
    }

    @Test func aClaimNobodyFinishedIsOfferedAgainOnTheNextLaunch() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let item = manifest(destination: .init(profile: "ops", sessionID: "s1"))
        try stage(store, item)
        let claimed = try #require(store.claim(id: item.id))
        #expect(store.pending().isEmpty)

        // The app was killed before the share was sent: nothing finished it.
        store.restoreClaimed()
        #expect(store.pending() == [item])
        #expect(!FileManager.default.fileExists(atPath: claimed.directory.path))
        let again = try #require(store.claim(id: nil, forServer: "anyone"))
        #expect(FileManager.default.fileExists(atPath: again.url(of: item.attachments[0]).path))

        store.finish(id: item.id)
        store.restoreClaimed()
        #expect(store.pending().isEmpty, "a finished share is not brought back")
    }

    @Test func pendingSharesAreOldestFirst() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let older = manifest(created: Date(timeIntervalSince1970: 1_000))
        let newer = manifest(created: Date(timeIntervalSince1970: 2_000))
        try stage(store, newer)
        try stage(store, older)
        #expect(store.pending().map(\.id) == [older.id, newer.id])
    }

    @Test func aShareMadeForAnotherServerIsNeverHandedToThisAccount() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let foreign = manifest(created: Date(timeIntervalSince1970: 1_000), destination: .init(profile: "ops", serverID: "other"))
        let mine = manifest(created: Date(timeIntervalSince1970: 2_000), destination: .init(serverID: "mine"))
        let unstamped = manifest(created: Date(timeIntervalSince1970: 3_000))
        for item in [foreign, mine, unstamped] { try stage(store, item) }

        // The oldest share is another account's: it is skipped (and stays for its own), the next one is taken.
        #expect(store.claim(id: nil, forServer: "mine")?.manifest.id == mine.id)
        #expect(store.pending().map(\.id) == [foreign.id, unstamped.id])
        #expect(store.claim(id: nil, forServer: "mine")?.manifest.id == unstamped.id, "a share without a stamp goes to anyone")
        #expect(store.claim(id: nil, forServer: "mine") == nil)
        #expect(store.claim(id: nil, forServer: "other")?.manifest.id == foreign.id, "its own account still gets it")
    }

    @Test func aShareOpenedByLinkForAnotherServerIsDropped() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let foreign = manifest(destination: .init(serverID: "other"))
        try stage(store, foreign)

        #expect(store.claim(id: foreign.id, forServer: "mine") == nil)
        #expect(store.pending().isEmpty, "the session it was made in is gone: nothing is left behind")
        #expect(store.claim(id: foreign.id, forServer: "other") == nil)
    }

    @Test func idsThatAreNotFileNamesAreRefused() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        #expect(throws: ShareImportStore.StoreError.invalidID) { try store.beginStaging(id: "../../Library") }
        #expect(throws: ShareImportStore.StoreError.invalidID) { try store.beginStaging(id: "") }
        #expect(store.claim(id: "../Pending") == nil)
    }

    @Test func abandonedStagingLeavesNothing() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let id = UUID().uuidString
        let directory = try store.beginStaging(id: id)
        store.abandonStaging(id: id)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func purgeRemovesOnlyStaleShares() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        let stale = manifest()
        let fresh = manifest()
        try stage(store, stale)
        try stage(store, fresh)
        let old = Date().addingTimeInterval(-10 * 24 * 3600)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: test.container.pending.appendingPathComponent(stale.id).path
        )
        store.purge()
        #expect(store.pending().map(\.id) == [fresh.id])
    }

    @Test func aManifestFromANewerAppIsNotRead() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        var item = manifest()
        item.version = ShareImport.currentVersion + 1
        try stage(store, item)
        #expect(store.pending().isEmpty)
    }
}

@Suite("Share context and link")
struct ShareContextTests {
    @Test func theSnapshotRoundTrips() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareContextStore(container: test.container)
        #expect(store.read() == nil)
        let context = ShareContext(
            signedIn: true, serverName: "kuvsh.pro",
            agents: [.init(profile: nil, title: "Hermes"), .init(profile: "ops", title: "Ops", avatarFile: "avatar.ops.1.png")],
            chats: [.init(sessionID: "s1", profile: "ops", title: "Deploy", agentTitle: "Ops", lastActive: Date(timeIntervalSince1970: 5))],
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        try store.write(context)
        #expect(store.read() == context)
        try store.write(.signedOut(at: Date(timeIntervalSince1970: 11)))
        #expect(store.read()?.signedIn == false)
    }

    @Test func aSnapshotOfANewerVersionIsIgnored() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareContextStore(container: test.container)
        var context = ShareContext(signedIn: true)
        context.version = ShareContext.currentVersion + 1
        try store.write(context)
        #expect(store.read() == nil)
    }

    @Test func theLinkCarriesTheShareID() {
        let url = ShareDeepLink.url(forShare: "ABC-123")
        #expect(url.absoluteString == "hermes://share?id=ABC-123")
        #expect(ShareDeepLink.parse(url) == .some("ABC-123"))
        #expect(ShareDeepLink.parse(URL(string: "hermes://share")!) == .some(nil))
        #expect(ShareDeepLink.parse(URL(string: "hermes://chat?session=1")!) == nil)
        #expect(ShareDeepLink.parse(URL(string: "https://share?id=1")!) == nil)
    }
}

@Suite("Share draft text")
struct ShareDraftTests {
    @Test func aLinkShowsItsTitleOverItsAddress() {
        let link = SharedLink(url: URL(string: "https://example.com/a")!, title: "An article")
        #expect(ShareDraft.compose(message: "", texts: [], links: [link]) == "An article\nhttps://example.com/a")
    }

    @Test func theNoteComesFirstAndPiecesAreSeparatedByABlankLine() {
        let link = SharedLink(url: URL(string: "https://example.com")!)
        let text = ShareDraft.compose(message: "  Summarize  ", texts: ["Quoted text\n"], links: [link])
        #expect(text == "Summarize\n\nQuoted text\n\nhttps://example.com")
    }

    @Test func aTitleThatIsTheAddressIsNotRepeated() {
        let link = SharedLink(url: URL(string: "https://example.com")!, title: "https://example.com")
        #expect(ShareDraft.compose(message: "", texts: [], links: [link]) == "https://example.com")
    }

    @Test func aSelectionIsQuotedUnderTheLink() {
        let link = SharedLink(url: URL(string: "https://example.com")!, title: "Page", selection: "one\ntwo")
        #expect(ShareDraft.compose(message: "", texts: [], links: [link]) == "Page\nhttps://example.com\n\n> one\n> two")
    }

    @Test func nothingSharedIsEmpty() {
        #expect(ShareDraft.compose(message: " ", texts: ["\n"], links: []).isEmpty)
    }

    @Test func hostsLoseTheirWWW() {
        #expect(ShareDraft.displayHost(of: URL(string: "https://www.example.com/x")!) == "example.com")
        #expect(ShareDraft.displayHost(of: URL(string: "https://docs.example.com/x")!) == "docs.example.com")
    }
}

@Suite("Share destinations")
struct ShareDestinationTests {
    @Test func theKindFollowsTheFieldsThatAreSet() {
        #expect(ShareDestination(profile: "ops").kind == .newChat)
        #expect(ShareDestination(profile: "ops", sessionID: "s1").kind == .chat(sessionID: "s1"))
        #expect(ShareDestination(profile: "ops", botChat: true).kind == .botChat)
        #expect(ShareDestination(roomID: "room-1").kind == .room(id: "room-1"))
        #expect(ShareDestination(profile: "ops", sessionID: "s1", roomID: "room-1").kind == .room(id: "room-1"))
        #expect(ShareDestination(profile: "ops").isNewChat && !ShareDestination(botChat: true).isNewChat)
    }

    @Test func aBotChatAndAGroupChatSurviveTheManifest() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareImportStore(container: test.container)
        for destination in [
            ShareDestination(profile: "ops", botChat: true, serverID: "gw"),
            ShareDestination(roomID: "room-1", serverID: "gw"),
        ] {
            let item = ShareImport(id: UUID().uuidString, destination: destination, text: "Look", attachments: [], autoSend: true)
            _ = try store.beginStaging(id: item.id)
            try store.commit(item)
            let claimed = try #require(store.claim(id: item.id, forServer: "gw"))
            #expect(claimed.manifest.destination == destination)
            #expect(claimed.manifest.destination.kind == destination.kind)
        }
    }

    @Test func aManifestWrittenBeforeBotChatsHasNeitherField() throws {
        let json = Data(#"{"profile":"ops","sessionID":"s1","serverID":"gw"}"#.utf8)
        let destination = try JSONDecoder().decode(ShareDestination.self, from: json)
        #expect(destination == ShareDestination(profile: "ops", sessionID: "s1", serverID: "gw"))
        #expect(destination.kind == .chat(sessionID: "s1"))
    }
}

@Suite("Share snapshot: bot chats and group chats")
struct ShareContextBotChatTests {
    @Test func botChatsAndGroupChatsRoundTrip() throws {
        let test = TestContainer()
        defer { test.remove() }
        let store = ShareContextStore(container: test.container)
        let context = ShareContext(
            signedIn: true, serverID: "gw",
            agents: [.init(profile: nil, title: "Hermes")],
            botChats: [.init(profile: "ops", title: "Ops", avatarFile: "avatar.ops.1.png"), .init(profile: nil, title: "Hermes")],
            groupChats: [
                .init(
                    roomID: "room-1", name: "Launch",
                    members: [.init(title: "Ops", avatarFile: "avatar.ops.1.png"), .init(title: "Scout")],
                    lastActive: Date(timeIntervalSince1970: 7)
                ),
            ],
            updatedAt: Date(timeIntervalSince1970: 10)
        )
        try store.write(context)
        #expect(store.read() == context)
        #expect(context.avatarFiles == ["avatar.ops.1.png"])
    }

    @Test func aSnapshotWrittenBeforeTheyWereOfferedStillReads() throws {
        let test = TestContainer()
        defer { test.remove() }
        let old = #"{"version":1,"signedIn":true,"serverName":"gw","agents":[{"profile":"ops","title":"Ops"}],"chats":[],"updatedAt":10}"#
        try FileManager.default.createDirectory(at: test.container.root, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: test.container.contextFile)
        let context = try #require(ShareContextStore(container: test.container).read())
        #expect(context.signedIn && context.agents.map(\.profile) == ["ops"])
        #expect(context.botChats.isEmpty && context.groupChats.isEmpty)
        #expect(context.serverID == nil)
    }

    @Test func everyAvatarTheSnapshotNamesIsKept() {
        let context = ShareContext(
            signedIn: true,
            agents: [.init(profile: "a", title: "A", avatarFile: "a.png")],
            botChats: [.init(profile: "b", title: "B", avatarFile: "b.png")],
            groupChats: [.init(roomID: "r", name: "R", members: [.init(title: "C", avatarFile: "c.png"), .init(title: "D")])],
            chats: [.init(sessionID: "s", profile: "e", title: "E", avatarFile: "e.png")]
        )
        #expect(context.avatarFiles == ["a.png", "b.png", "c.png", "e.png"])
    }
}
