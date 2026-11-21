import Foundation
import HermesCore
import Testing

@testable import Hermes

/// "Needs your input" for the prompt kinds beyond approval and clarify: a masked input, a generic request and the
/// connection card, which the server does not report as waiting (it calls such a session "working").
@MainActor
struct AwaitingInputPromptTests {
    private func make() -> (AwaitingInput, FakeGateway) {
        let gateway = FakeGateway()
        let sleeper = ManualSleeper()
        let sleep: Sleep = { duration in
            if duration > .zero { try await sleeper.sleep(duration) }
        }
        return (AwaitingInput(gateway: gateway, sleep: sleep, pollInterval: .seconds(6)), gateway)
    }

    private func secret(_ id: String = "srq-s") -> ServerRequest {
        .input(InputRequest(id: id, sessionID: "rt1", kind: .secret, method: "secret", envVar: "K", prompt: "Key?"))
    }

    private func other(_ id: String = "srq-o") -> ServerRequest {
        .other(OtherRequest(id: id, sessionID: "rt1", method: "mcp.future", kind: .unknown, text: "Allow?"))
    }

    private func operation(seq: Int = 1, deadline: Double = 0, settled: Bool = false) -> ServerRequest {
        .connection(ConnectionRequest(
            opID: "op-1", sessionID: "rt1", seq: seq, deadlineAt: deadline,
            targets: [ConnectionTarget(name: "audit-mcp", state: settled ? .connected : .pending)], isSettled: settled
        ))
    }

    private func active(_ status: String) -> ActiveSession {
        ActiveSession(runtimeID: "rt1", storedID: "stored1", status: status)
    }

    @Test(arguments: ["input", "other", "connection"])
    func everyKindMarksItsChatUntilItIsAnswered(kind: String) {
        let (tracker, _) = make()
        let request = switch kind {
        case "input": secret()
        case "other": other()
        default: operation()
        }
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [])
        tracker.receive(request)
        #expect(tracker.isAwaiting("stored1") && tracker.count == 1)
        tracker.resolve(requestID: request.id)
        #expect(!tracker.isAwaiting("stored1") && tracker.storedIDs.isEmpty)
    }

    @Test func aSettledConnectionFrameWithdrawsTheCard() {
        let (tracker, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [])
        tracker.receive(operation())
        #expect(tracker.isAwaiting("stored1"))
        tracker.receive(operation(seq: 3, settled: true))
        #expect(!tracker.isAwaiting("stored1"))
    }

    @Test func aNewerFrameOfTheSameOperationIsStillOneWaitingChat() {
        let (tracker, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [])
        tracker.receive(operation())
        tracker.receive(operation(seq: 2))
        #expect(tracker.count == 1)
    }

    @Test func aConnectionCardOutlivesAServerListThatCallsItsSessionWorking() async {
        let (tracker, gateway) = make()
        gateway.update { $0.activeSessions = [active("working")] }
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [operation()])
        tracker.start()
        #expect(await eventually { tracker.hasLiveStatus })
        #expect(tracker.isAwaiting("stored1"), "the server does not report a connection card as waiting")
        tracker.stop()
    }

    @Test func aMaskedInputThatTheServerNoLongerWaitsForIsDropped() async {
        let (tracker, gateway) = make()
        gateway.update { $0.activeSessions = [active("working")] }
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [secret()])
        tracker.start()
        #expect(await eventually { tracker.hasLiveStatus })
        #expect(!tracker.isAwaiting("stored1"))
        tracker.stop()
    }

    @Test func aServerThatReportsWaitingMarksTheChatWhateverTheKind() async {
        let (tracker, gateway) = make()
        gateway.update { $0.activeSessions = [active("waiting")] }
        tracker.start()
        #expect(await eventually { tracker.isAwaiting("stored1") })
        tracker.stop()
    }

    @Test func aConnectionCardStopsWaitingAtItsDeadlineAndNeverBefore() {
        let (tracker, _) = make()
        let deadline = 2_000_000_000.0
        tracker.now = { Date(timeIntervalSince1970: deadline - 10) }
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [operation(deadline: deadline)])
        #expect(tracker.isAwaiting("stored1"))

        tracker.now = { Date(timeIntervalSince1970: deadline + 10) }
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [operation(deadline: deadline)])
        #expect(!tracker.isAwaiting("stored1"), "a missed settlement frame cannot leave the chat marked for good")

        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [operation(deadline: 0)])
        #expect(tracker.isAwaiting("stored1"), "no deadline: the card waits for its settlement")
    }

    @Test func aFinishedTurnDropsEveryKind() {
        let (tracker, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [secret(), other("srq-o2"), operation()])
        #expect(tracker.isAwaiting("stored1"))
        tracker.receive(GatewayEvent(sessionID: "rt1", kind: .messageComplete(MessageCompletion(text: "Done", status: .complete))))
        #expect(!tracker.isAwaiting("stored1"))
    }
}
