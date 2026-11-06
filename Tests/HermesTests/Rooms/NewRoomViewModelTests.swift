// swiftlint:disable line_length - fixtures and scripted fakes spell out whole values
import Foundation
import HermesCore
import Synchronization
import Testing
@testable import Hermes

@MainActor
struct NewRoomViewModelTests {
    private func makeModel(
        bots: [BotProfile], service: FakeRoomService = FakeRoomService(), onCreated: @escaping @MainActor (HostedRoom) -> Void = { _ in }
    ) async -> (NewRoomViewModel, FakeRoomService) {
        let gateway = FakeGateway()
        gateway.update { $0.bots = bots }
        let botsModel = BotsViewModel(gateway: gateway, sleep: noSleep)
        await botsModel.loadIfNeeded()
        let counter = Mutex(0)
        let model = NewRoomViewModel(service: service, bots: botsModel, onCreated: onCreated, makeID: {
            "room-\(counter.withLock { value -> Int in value += 1; return value })"
        })
        return (model, service)
    }

    private let bots = [
        BotProfile(name: "default", isDefault: true), BotProfile(name: "scout", displayName: "Scout"), BotProfile(name: "scribe", displayName: "Scribe"),
    ]

    @Test func twoToSixBotsAndANameMakeARoom() async {
        let (model, _) = await makeModel(bots: bots)
        #expect(!model.canCreate && model.membersHint == "Pick 2 to 6 bots.")
        model.toggle(bots[1])
        #expect(!model.canCreate && model.membersHint == "Pick at least one more bot.")
        model.toggle(bots[2])
        #expect(model.canCreate && model.membersHint == "2 bots")
        #expect(model.effectiveName == "Scout, Scribe")
        model.name = "  Launch  "
        #expect(model.effectiveName == "Launch")
        model.toggle(bots[1])
        #expect(!model.canCreate)
    }

    @Test func aRoomSeatsAtMostSixBots() async {
        let many = (1...8).map { BotProfile(name: "bot\($0)") }
        let (model, _) = await makeModel(bots: many)
        many.forEach(model.toggle)
        #expect(model.picked.count == 6 && model.isFull)
        #expect(!model.canToggle(many[7]) && model.canToggle(many[0]))
    }

    @Test func hiddenBotsCannotBePicked() async {
        let hidden = BotProfile(name: "ghost", meta: BotMeta(hidden: true))
        let (model, _) = await makeModel(bots: bots + [hidden])
        #expect(!model.candidates.map(\.name).contains("ghost"))
    }

    @Test func createSendsTheRosterWithTheHermesHandleAndReportsTheRoom() async {
        var created: HostedRoom?
        let (model, service) = await makeModel(bots: bots, onCreated: { created = $0 })
        model.toggle(bots[0])
        model.toggle(bots[1])
        model.name = "Launch"
        #expect(await model.create())
        let call = service.read { $0.created }
        #expect(call.count == 1 && call[0].id == "room-1" && call[0].name == "Launch")
        #expect(call[0].members.map(\.handle) == ["hermes", "scout"])
        #expect(call[0].members.map(\.profile) == ["default", "scout"])
        #expect(created?.roomID == "room-1" && model.created?.name == "Launch")
    }

    @Test func aRetryAfterAnUncertainAnswerKeepsTheIdAndARefusalStartsOver() async {
        let (model, service) = await makeModel(bots: bots)
        model.toggle(bots[1])
        model.toggle(bots[2])
        service.update { $0.onceErrors["create"] = GatewayError.timeout(method: "groups.create") }
        #expect(!(await model.create()))
        service.update { $0.onceErrors["create"] = GatewayError.rpc(code: 5111, message: "member 1 profile 'x' is not local to this gateway") }
        #expect(!(await model.create()))
        #expect(model.toast?.text == "The gateway refused the group chat: member 1 profile 'x' is not local to this gateway")
        #expect(await model.create())
        #expect(service.read { $0.created.map(\.id) } == ["room-2"])
    }
}
// swiftlint:enable line_length
