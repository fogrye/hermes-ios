// swiftlint:disable line_length - fixtures and scripted fakes spell out whole values
import Foundation
import HermesCore
import Testing
@testable import Hermes

@MainActor
struct RoomsViewModelTests {
    private typealias Fixture = RoomEventFixture

    private func makeModel(
        _ service: FakeRoomService = FakeRoomService(), bots: [BotProfile] = [], sleeper: ManualSleeper = ManualSleeper()
    ) -> (RoomsViewModel, FakeRoomService, ManualSleeper) {
        let gateway = FakeGateway()
        gateway.update { $0.bots = bots }
        let resolver = RoomMemberResolver(bots: BotsViewModel(gateway: gateway, sleep: sleeper.sleep))
        return (RoomsViewModel(service: service, resolver: resolver, sleep: sleeper.sleep, now: { testNow }), service, sleeper)
    }

    // MARK: Capabilities

    @Test func aGatewayWithoutTheRoomDriverHostsNoRooms() async {
        let service = FakeRoomService()
        service.update { $0.capabilities = .success(RoomCapabilities(driver: false, methods: RoomCapabilities.requiredMethods)) }
        service.seed(Fixture.room())
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(!model.capabilitiesAvailable)
        #expect(model.rooms.isEmpty)
        #expect(model.loadState == .loaded)
        #expect(service.count("list") == 0)
    }

    @Test func aGatewayThatDoesNotKnowGroupsIsNotAFailure() async {
        let service = FakeRoomService()
        service.update { $0.capabilities = .failure(GatewayError.rpc(code: -32601, message: "unknown method: groups.capabilities")) }
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(!model.capabilitiesAvailable)
        #expect(model.loadState == .loaded)
        #expect(model.toast == nil)
    }

    @Test func aLostConnectionIsAFailedLoadAndRefreshRecovers() async {
        let service = FakeRoomService()
        service.seed(Fixture.room())
        service.update { $0.capabilities = .failure(GatewayError.notConnected) }
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(model.loadState == .failed("Couldn't load group chats"))
        #expect(!model.capabilitiesAvailable)

        service.update { $0.capabilities = .success(RoomCapabilities(driver: true, methods: RoomCapabilities.requiredMethods)) }
        await model.refresh()
        #expect(model.loadState == .loaded)
        #expect(model.capabilitiesAvailable)
        #expect(model.rooms.map(\.room.name) == ["Launch"])
    }

    // MARK: Rows

    @Test func rowsCarryNameMemberCountPreviewAndOrderByLatestMessage() async throws {
        let service = FakeRoomService()
        service.seed(Fixture.room("old", name: "Old", updated: 500), events: [
            Fixture.userMessage("old", seq: 1, text: "first"),
            Fixture.memberMessage("old", seq: 2, member: "scout", text: "Done.\nSecond line"),
        ])
        service.seed(Fixture.room("new", name: "New", members: ["scout", "scribe", "ledger"], updated: 100), events: [
            Fixture.userMessage("new", seq: 1, text: "hello everyone"),
        ])
        let gateway = FakeGateway()
        gateway.update { $0.bots = [BotProfile(name: "scout", displayName: "Scout the Bot")] }
        let botsModel = BotsViewModel(gateway: gateway, sleep: noSleep)
        await botsModel.loadIfNeeded()
        let model = RoomsViewModel(service: service, resolver: RoomMemberResolver(bots: botsModel), sleep: noSleep, now: { testNow })
        await model.loadIfNeeded()
        // The row's activity is its newest message, not the room's `updated_at`.
        #expect(model.rooms.map(\.room.name) == ["Old", "New"])
        let old = try #require(model.rooms.first { $0.id == "old" })
        let new = try #require(model.rooms.first { $0.id == "new" })
        #expect(old.preview == "Scout the Bot: Done.")
        #expect(new.preview == "You: hello everyone")
        #expect(new.memberCount == 3)
        #expect(old.previewDate == Date(timeIntervalSince1970: 2))
    }

    @Test func aRoomWithoutMessagesHasNoPreviewAndSortsByItsLastChange() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("a", name: "Quiet", updated: 10))
        service.seed(Fixture.room("b", name: "Newer", updated: 20))
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(model.rooms.map(\.room.name) == ["Newer", "Quiet"])
        #expect(model.rooms.allSatisfy { $0.preview == nil })
    }

    @Test func aMemberAskingTheUserOrAnApprovalNeedsYou() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("ask"), events: [
            Fixture.userMessage("ask", seq: 1, text: "plan"),
            Fixture.memberMessage("ask", seq: 2, member: "scout", text: "Which day, @user?"),
        ])
        service.seed(
            Fixture.room("approve"), events: [Fixture.userMessage("approve", seq: 1, text: "run it")],
            driver: RoomDriverStatus(working: true, pendingActions: [Fixture.approval(member: "scout")])
        )
        service.seed(Fixture.room("calm"), events: [Fixture.userMessage("calm", seq: 1, text: "hi")])
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(model.rooms.filter(\.needsYou).map(\.id).sorted() == ["approve", "ask"])
        #expect(model.needsYouCount == 2)
    }

    @Test func aRoomWhoseMembersWorkShowsWorkingAndPollsFaster() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("busy"), events: [Fixture.userMessage("busy", seq: 1, text: "go")], driver: RoomDriverStatus(
            working: true, memberActivity: [RoomMemberActivity(memberID: "scout", status: .running)]
        ))
        let (model, _, _) = makeModel(service)
        #expect(model.pollInterval == RoomsViewModel.idleInterval)
        await model.loadIfNeeded()
        #expect(model.rooms.first?.working == true)
        #expect(model.anyWorking)
        #expect(model.pollInterval == RoomsViewModel.busyInterval)
    }

    @Test func disbandedRoomsAreNotListed() async {
        let service = FakeRoomService()
        var gone = Fixture.room("gone")
        gone.disbandedAt = Date(timeIntervalSince1970: 5)
        service.seed(gone)
        service.seed(Fixture.room("live"))
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(model.rooms.map(\.id) == ["live"])
    }

    // MARK: Cost

    @Test func aRoomWhoseLogDidNotGrowIsNotReadAgain() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("r"), events: [Fixture.userMessage("r", seq: 1, text: "hi")])
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        await model.refresh()
        #expect(service.count("log") == 1)
        #expect(service.count("state") == 2)
        service.append(Fixture.memberMessage("r", seq: 2, member: "scout", text: "hello"))
        await model.refresh()
        #expect(service.count("log") == 2)
        #expect(service.read { $0.logRequests.map(\.since) } == [0, 1], "the second read asks only for what followed the first")
        #expect(model.rooms.first?.preview == "scout: hello")
    }

    @Test func thePreviewReadsOnlyTheTailOfALongLog() async {
        let service = FakeRoomService()
        let events = (1...400).map { Fixture.userMessage("r", seq: $0, text: "m\($0)") }
        service.seed(Fixture.room("r"), events: events)
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(service.read { $0.logRequests.map(\.since) } == [400 - RoomsViewModel.previewWindow])
        #expect(model.rooms.first?.preview == "You: m400")
    }

    @Test func oneRoomThatFailsToAnswerDoesNotHideTheOthers() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("a", name: "A"), events: [Fixture.userMessage("a", seq: 1, text: "x")])
        service.seed(Fixture.room("b", name: "B"), events: [Fixture.userMessage("b", seq: 1, text: "y")])
        service.update { $0.onceErrors["state"] = GatewayError.timeout(method: "groups.state") }
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        #expect(model.rooms.count == 2)
    }

    // MARK: Polling

    @Test func startPollsAndSleepsForTheIntervalOfTheNewestState() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("r"), events: [Fixture.userMessage("r", seq: 1, text: "x")])
        let (model, _, sleeper) = makeModel(service)
        model.start()
        model.start()
        #expect(await eventually { sleeper.pendingCount == 1 })
        #expect(sleeper.requestedDurations == [RoomsViewModel.idleInterval])
        #expect(model.rooms.count == 1)

        service.update { $0.drivers["r"] = RoomDriverStatus(working: true, memberActivity: [RoomMemberActivity(memberID: "scout", status: .running)]) }
        sleeper.releaseAll()
        #expect(await eventually { sleeper.requestedDurations.count == 2 })
        #expect(sleeper.requestedDurations.last == RoomsViewModel.busyInterval)
        model.stop()
        #expect(await eventually { sleeper.pendingCount == 0 })
    }

    // MARK: Local changes

    @Test func aCreatedRoomShowsAtOnceAndADisbandedOneGoes() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("a", name: "A"))
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()
        model.add(Fixture.room("b", name: "B"))
        model.add(Fixture.room("b", name: "B"))
        #expect(model.rooms.map(\.id) == ["b", "a"])
        model.rename(roomID: "a", to: "Alpha")
        #expect(model.rooms.last?.room.name == "Alpha")
        model.remove(roomID: "b")
        #expect(model.rooms.map(\.id) == ["a"])
    }

    /// A poll that started before a local change answers with the list as it was: that answer must not undo the change.
    @Test func aPollThatWasAlreadyRunningDoesNotUndoACreateDisbandOrRename() async {
        let service = FakeRoomService()
        service.seed(Fixture.room("a", name: "A"))
        service.seed(Fixture.room("c", name: "C"))
        let (model, _, _) = makeModel(service)
        await model.loadIfNeeded()

        let gate = AsyncGate()
        service.update { $0.listGate = gate }
        let poll = Task { await model.refresh() }
        #expect(await eventually { gate.waiterCount == 1 })

        model.add(Fixture.room("b", name: "B"))
        model.rename(roomID: "a", to: "Alpha")
        model.remove(roomID: "c")
        gate.open()
        await poll.value

        #expect(Set(model.rooms.map(\.id)) == ["a", "b"], "the old answer neither dropped the new room nor brought the disbanded one back")
        #expect(model.rooms.first { $0.id == "a" }?.room.name == "Alpha")

        // The next poll starts after the change and is believed.
        service.update { $0.listGate = nil }
        service.seed(Fixture.room("b", name: "B"))
        service.update { $0.rooms.removeAll { $0.roomID == "c" } }
        await model.refresh()
        #expect(Set(model.rooms.map(\.id)) == ["a", "b"])
    }
}
// swiftlint:enable line_length
