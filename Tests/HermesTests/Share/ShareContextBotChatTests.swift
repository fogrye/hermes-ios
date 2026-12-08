import Foundation
import HermesCore
import HermesShare
import Testing
@testable import Hermes

/// What the snapshot offers the share sheet besides agents and chats: each agent's Bot Chat and the group chats, recent
/// first, each with the looks (avatar files) it draws.
@Suite("Share sheet snapshot: Bot Chats and group chats")
@MainActor
struct ShareContextBotChatTests {
    private func bot(
        _ name: String, isDefault: Bool = false, hiddenFor hidden: Bool = false, pinned: Bool = false, active: Double? = nil
    ) -> BotProfile {
        BotProfile(
            name: name, isDefault: isDefault,
            lastSession: active.map { BotSessionRef(id: "s-\(name)", lastActive: Date(timeIntervalSince1970: $0)) },
            meta: (hidden || pinned) ? BotMeta(pinned: pinned, hidden: hidden) : nil
        )
    }

    private func row(
        _ id: String, name: String = "Room", members: [String] = ["ops", "scout"], updated: Double = 100, preview: Double? = nil
    ) -> RoomsViewModel.Row {
        var room = RoomEventFixture.room(id, name: name, members: members, updated: updated)
        room.name = name
        return RoomsViewModel.Row(
            room: room, preview: preview.map { _ in "hello" }, previewDate: preview.map { Date(timeIntervalSince1970: $0) },
            needsYou: false, working: false
        )
    }

    private func context(bots: [BotProfile], rooms: [RoomsViewModel.Row] = [], faces: [String: String] = [:]) -> ShareContext {
        ShareContextBuilder.build(
            serverName: "gw", serverID: "gw-digest", bots: bots, sessions: [], rooms: rooms,
            avatarFile: { faces[$0.name] }
        )
    }

    // MARK: Bot Chats

    @Test func botChatsAreTheAgentsMostRecentlyActiveFirstWhateverThePinOrder() {
        let bots = [
            bot("default", isDefault: true, active: 10), bot("pinned", pinned: true, active: 1),
            bot("busy", active: 50), bot("idle"),
        ]
        let context = context(bots: bots)
        #expect(context.agents.map(\.profile) == [nil, "pinned", "busy", "idle"], "agents keep the default-first, pinned-first order")
        #expect(context.botChats.map(\.profile) == ["busy", nil, "pinned", "idle"], "Bot Chats are recent first")
    }

    @Test func aHiddenAgentKeepsItsBotChatAfterTheVisibleOnes() {
        let bots = [bot("default", isDefault: true, active: 1), bot("secret", hiddenFor: true, active: 99), bot("ops", active: 5)]
        let context = context(bots: bots)
        #expect(context.botChats.map(\.profile) == ["ops", nil, "secret"], "hiding is a Bots-list choice; hidden agents come last")
    }

    @Test func theHiddenDefaultAgentStillOffersANewChatAndItsBotChat() {
        let context = context(bots: [bot("default", isDefault: true, hiddenFor: true), bot("ops")])
        #expect(context.agents.first?.profile == nil && context.agents.first?.title == "Hermes")
        #expect(context.agents.map(\.profile) == [nil, "ops"])
        #expect(context.botChats.map(\.profile).contains(nil))
    }

    @Test func hiddenAgentsAreOfferedForNewChatsInTheNewChatPickersOrder() {
        let bots = [
            bot("default", isDefault: true, hiddenFor: true), bot("quiet", hiddenFor: true, active: 90), bot("pinned", pinned: true),
            bot("busy", active: 50),
        ]
        let context = context(bots: bots)
        #expect(context.agents.map(\.profile) == NewChatAgentSheet.ordered(bots).map { ProfileScope.normalized($0.name) })
        #expect(context.agents.map(\.profile) == [nil, "pinned", "quiet", "busy"])
    }

    @Test func theDefaultAgentIsOfferedEvenWhenTheListHoldsNone() {
        let context = context(bots: [bot("ops")])
        #expect(context.agents.map(\.profile) == [nil, "ops"])
        #expect(context.agents.first?.title == "Hermes")
    }

    @Test func aBotChatCarriesTheAgentsTitleAndLook() {
        let context = context(bots: [bot("default", isDefault: true), bot("ops")], faces: ["ops": "avatar.ops.abc.png"])
        let ops = context.botChats.first { $0.profile == "ops" }
        #expect(ops?.title == "ops" && ops?.avatarFile == "avatar.ops.abc.png")
        #expect(context.botChats.first { $0.profile == nil }?.title == "Hermes", "the default agent is the unscoped profile")
    }

    @Test func botChatsNeverExceedTheLimit() {
        let bots = (0..<(ShareContextBuilder.maxBotChats + 5)).map { bot("b\($0)", active: Double($0)) }
        let context = context(bots: bots)
        #expect(context.botChats.count == ShareContextBuilder.maxBotChats)
        #expect(context.botChats.first?.profile == "b\(ShareContextBuilder.maxBotChats + 4)")
    }

    // MARK: Group chats

    @Test func groupChatsAreNewestActivityFirstAndKeepTheirIDs() {
        let rooms = [
            row("old", name: "Old", updated: 100), row("new", name: "New", updated: 100, preview: 500),
            row("mid", name: "Mid", updated: 300),
        ]
        let context = context(bots: [bot("ops"), bot("scout")], rooms: rooms)
        #expect(context.groupChats.map(\.roomID) == ["new", "mid", "old"])
        #expect(context.groupChats.map(\.name) == ["New", "Mid", "Old"])
        #expect(context.groupChats.first?.lastActive == Date(timeIntervalSince1970: 500), "the newest message dates the room")
    }

    @Test func aGroupChatDrawsItsMembersFacesInRosterOrder() {
        let context = context(
            bots: [bot("ops"), bot("scout"), bot("writer")],
            rooms: [row("r1", members: ["scout", "ops", "writer"])],
            faces: ["ops": "ops.png", "scout": "scout.png"]
        )
        let members = context.groupChats.first?.members
        #expect(members?.map(\.title) == ["scout", "ops", "writer"])
        #expect(members?.map(\.avatarFile) == ["scout.png", "ops.png", nil], "a face still on its way shows the initial")
    }

    @Test func aHiddenBotStillHasItsFaceInTheGroupItIsIn() {
        let context = context(
            bots: [bot("ops"), bot("secret", hiddenFor: true)], rooms: [row("r1", members: ["ops", "secret"])],
            faces: ["secret": "secret.png"]
        )
        #expect(context.groupChats.first?.members.last?.avatarFile == "secret.png")
    }

    @Test func aMemberWhoseBotIsGoneShowsItsHandle() {
        let context = context(bots: [bot("ops")], rooms: [row("r1", members: ["ops", "ghost"])])
        #expect(context.groupChats.first?.members.map(\.title) == ["ops", "ghost"])
        #expect(context.groupChats.first?.members.last?.avatarFile == nil)
    }

    @Test func aRoomWithoutANameIsCalledByItsMembers() {
        let context = context(bots: [bot("ops"), bot("scout")], rooms: [row("r1", name: "")])
        #expect(context.groupChats.first?.name == "ops, scout")
    }

    @Test func noRoomsIsNoGroupChats() {
        #expect(context(bots: [bot("ops")]).groupChats.isEmpty)
    }

    @Test func groupChatsNeverExceedTheLimit() {
        let rooms = (0..<(ShareContextBuilder.maxGroupChats + 3)).map { row("r\($0)", updated: Double($0)) }
        let context = context(bots: [bot("ops"), bot("scout")], rooms: rooms)
        #expect(context.groupChats.count == ShareContextBuilder.maxGroupChats)
        #expect(context.groupChats.first?.roomID == "r\(ShareContextBuilder.maxGroupChats + 2)")
    }

    // MARK: The stamp and the files

    @Test func theSnapshotKeepsItsServerStampAndNamesEveryAvatarItUses() {
        let context = context(
            bots: [bot("default", isDefault: true), bot("ops"), bot("scout")],
            rooms: [row("r1", members: ["ops", "scout"])],
            faces: ["default": "default.png", "ops": "ops.png", "scout": "scout.png"]
        )
        #expect(context.serverID == "gw-digest")
        #expect(context.avatarFiles == ["default.png", "ops.png", "scout.png"])
    }

    @Test func aPickInTheSheetBecomesADestinationStampedWithTheServer() {
        let context = context(bots: [bot("ops")], rooms: [row("r1")])
        let agent = context.botChats[0]
        let botDestination = agent.botChatDestination(serverID: context.serverID)
        #expect(botDestination == ShareDestination(profile: "ops", botChat: true, serverID: "gw-digest"))
        let room = context.groupChats[0]
        #expect(room.destination(serverID: context.serverID) == ShareDestination(roomID: "r1", serverID: "gw-digest"))
        #expect(agent.newChatDestination(serverID: nil) == ShareDestination(profile: "ops"))
    }

    // MARK: The publisher

    @MainActor
    private struct PublisherRig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-share-ctx-\(UUID().uuidString)", isDirectory: true)
        let service = FakeRoomService()
        let bots: BotsViewModel
        let chatList: ChatListViewModel
        var store: ShareContextStore { ShareContextStore(container: ShareContainer(root: root)) }

        init() {
            let gateway = FakeGateway()
            gateway.update { $0.bots = [BotProfile(name: "default", isDefault: true), BotProfile(name: "ops"), BotProfile(name: "scout")] }
            bots = BotsViewModel(gateway: gateway, sleep: noSleep)
            chatList = ChatListViewModel(dashboard: FakeDashboard(), gateway: FakeGateway(), pins: .isolated(), sleep: noSleep)
            service.seed(RoomEventFixture.room("r1", name: "Launch", members: ["ops", "scout"]))
        }

        func makePublisher(rooms: RoomsViewModel) -> ShareContextPublisher {
            ShareContextPublisher(
                container: ShareContainer(root: root), serverName: "gw", serverID: "digest", chatList: chatList, bots: bots, rooms: rooms
            )
        }

        func makeRooms() -> RoomsViewModel { RoomsViewModel(service: service, sleep: noSleep, now: { testNow }) }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func theSnapshotTheAppWritesCarriesTheGroupChatsOfTheBotsList() async {
        let rig = PublisherRig()
        defer { rig.remove() }
        await rig.bots.loadIfNeeded()
        let rooms = rig.makeRooms()
        let publisher = rig.makePublisher(rooms: rooms)

        publisher.publishNow()
        #expect(await eventually { rig.store.read() != nil })
        #expect(rig.store.read()?.groupChats.isEmpty == true, "before the list answers there is nothing to name")
        #expect(rig.store.read()?.botChats.map(\.profile) == [nil, "ops", "scout"])

        await rooms.loadIfNeeded()
        publisher.publishNow()
        #expect(await eventually { rig.store.read()?.groupChats.map(\.name) == ["Launch"] })
        #expect(rig.store.read()?.groupChats.first?.members.map(\.title) == ["ops", "scout"])
        await publisher.stop()
    }

    @Test func aLaunchBeforeTheListAnswersKeepsTheGroupChatsTheLastLaunchLeft() async throws {
        let rig = PublisherRig()
        defer { rig.remove() }
        await rig.bots.loadIfNeeded()
        let left = ShareContext(
            signedIn: true, serverID: "digest",
            groupChats: [.init(roomID: "r1", name: "Launch", members: [.init(title: "ops")])], updatedAt: Date(timeIntervalSince1970: 1)
        )
        try rig.store.write(left)

        // The next launch: the list has not loaded yet, so it must not wipe what the sheet can offer.
        let rooms = rig.makeRooms()  // the publisher holds it weakly, as the session owns it
        let publisher = rig.makePublisher(rooms: rooms)
        publisher.publishNow()
        #expect(await eventually { (rig.store.read()?.updatedAt ?? .distantPast) > left.updatedAt })
        #expect(rig.store.read()?.groupChats == left.groupChats)
        #expect(rig.store.read()?.botChats.isEmpty == false, "the rest of the snapshot is current")
        await publisher.stop()
    }

    @Test func whatAnotherServerLeftIsNotKept() async throws {
        let rig = PublisherRig()
        defer { rig.remove() }
        await rig.bots.loadIfNeeded()
        try rig.store.write(ShareContext(
            signedIn: true, serverID: "another",
            groupChats: [.init(roomID: "x", name: "Not yours", members: [])], updatedAt: Date(timeIntervalSince1970: 1)
        ))
        let rooms = rig.makeRooms()
        let publisher = rig.makePublisher(rooms: rooms)
        publisher.publishNow()
        #expect(await eventually { (rig.store.read()?.updatedAt ?? .distantPast) > Date(timeIntervalSince1970: 1) })
        #expect(rig.store.read()?.groupChats.isEmpty == true)
        await publisher.stop()
    }

    @Test func aGatewayThatCannotHostRoomsOffersNoGroupChats() async {
        let rig = PublisherRig()
        defer { rig.remove() }
        await rig.bots.loadIfNeeded()
        rig.service.update { $0.capabilities = .success(RoomCapabilities(driver: false)) }
        let rooms = rig.makeRooms()
        await rooms.loadIfNeeded()
        let publisher = rig.makePublisher(rooms: rooms)
        publisher.publishNow()
        #expect(await eventually { rig.store.read() != nil })
        #expect(rig.store.read()?.groupChats.isEmpty == true)
        await publisher.stop()
    }

    @Test func theListTellsTheSnapshotWhenItChanges() async {
        let rig = PublisherRig()
        defer { rig.remove() }
        let rooms = rig.makeRooms()
        var changes = 0
        rooms.onListChanged = { changes += 1 }
        await rooms.loadIfNeeded()
        #expect(changes >= 1, "the first list is news")
        let before = changes
        await rooms.refresh()
        #expect(changes == before, "the same list is not")
        rooms.rename(roomID: "r1", to: "Renamed")
        #expect(changes == before + 1)
        rooms.remove(roomID: "r1")
        #expect(changes == before + 2)
    }
}
