import Foundation
import HermesCore
import Testing
@testable import Hermes

@Suite("Lock Screen approval policy")
struct LockScreenApprovalPolicyTests {
    private func request(
        _ command: String,
        reason: String = "world/other-writable permissions",
        choices: [ApprovalChoice] = [.once, .session, .always, .deny]
    ) -> ApprovalRequest {
        ApprovalRequest(id: "srq-1", sessionID: "rt", command: command, description: reason, choices: choices, toolName: "terminal")
    }

    @Test func plainContainedCommandIsAnswerable() {
        #expect(LockScreenApprovalPolicy.verdict(for: request("chmod -R 777 /tmp/hermes-lockscreen-probe-dir")) == .answerable)
    }

    @Test(arguments: [
        "chmod -R 777 /", "chmod 777 ~", "chmod 777 /etc", "chmod 777 *", "chmod 777 a; rm b", "chmod 777 $(pwd)",
        "sudo chmod 777 /tmp/x", "chmod 777 /tmp/x\nrm -rf /tmp/y", "chmod 777 ../x", "chmod 777 /tmp/\u{202E}x",
    ])
    func risky(command: String) {
        #expect(!LockScreenApprovalPolicy.verdict(for: request(command)).canAnswerHere)
    }

    @Test func reasonOutsideTheShortListGoesToTheApp() {
        #expect(!LockScreenApprovalPolicy.verdict(for: request("rm -rf build", reason: "recursive delete")).canAnswerHere)
        #expect(!LockScreenApprovalPolicy.verdict(for: request("chmod 777 /tmp/x", reason: "delete in root path")).canAnswerHere)
    }

    @Test func guardianDeniedAndLongCommandsGoToTheApp() {
        #expect(!LockScreenApprovalPolicy.verdict(for: request("chmod 777 /tmp/x", choices: [.once, .deny])).canAnswerHere)
        let long = "chmod 777 /tmp/" + String(repeating: "a", count: 120)
        #expect(!LockScreenApprovalPolicy.verdict(for: request(long)).canAnswerHere)
    }
}

@Suite("Turn tracker")
struct TurnTrackerTests {
    private let date = Date(timeIntervalSince1970: 1_000)

    private func event(_ kind: GatewayEvent.Kind, seq: Int? = nil) -> GatewayEvent {
        GatewayEvent(sessionID: "rt", seq: seq, kind: kind)
    }

    @Test func turnRunsThroughStepsAndFinishes() {
        var tracker = TurnTracker()
        #expect(tracker.apply(event(.messageStart(turnID: "t1")), now: date) == .started(runtimeID: "rt"))
        #expect(tracker.apply(event(.messageDelta(text: "hi", segment: 0, turnID: "t1")), now: date) == .updated(runtimeID: "rt"))
        #expect(tracker.turn(runtimeID: "rt")?.step == .writing)
        let start = ToolStart(toolID: "c1", name: "terminal", context: "ls", args: .object(["command": .string("ls")]))
        _ = tracker.apply(event(.toolStart(start)), now: date)
        if case .tool = tracker.turn(runtimeID: "rt")?.step {} else { Issue.record("expected a tool step") }
        let done = MessageCompletion(text: "ok", status: .complete)
        #expect(tracker.apply(event(.messageComplete(done)), now: date) == .finished(runtimeID: "rt", .done(excerpt: "ok")))
        #expect(tracker.turn(runtimeID: "rt") == nil)
    }

    @Test func replayedStartAndStaleSequenceAreIgnored() {
        var tracker = TurnTracker()
        _ = tracker.apply(event(.messageStart(turnID: "t1"), seq: 1), now: date)
        _ = tracker.apply(event(.messageComplete(MessageCompletion(text: "", status: .complete)), seq: 2), now: date)
        #expect(tracker.apply(event(.messageStart(turnID: "t1"), seq: 3), now: date) == nil)
        #expect(tracker.apply(event(.messageDelta(text: "late", segment: 0, turnID: "t1"), seq: 4), now: date) == nil)
        #expect(tracker.apply(event(.messageStart(turnID: "t2"), seq: 2), now: date) == nil)
    }

    @Test func requestIsHeldUntilResolvedOrTheToolCompletes() {
        var tracker = TurnTracker()
        _ = tracker.apply(event(.messageStart(turnID: "t1")), now: date)
        let approval = ApprovalRequest(
            id: "srq-1", sessionID: "rt", command: "ls", description: "x", choices: [.once, .deny], toolName: nil
        )
        #expect(tracker.apply(.approval(approval), now: date) == .updated(runtimeID: "rt"))
        #expect(tracker.turn(runtimeID: "rt")?.request == .approval(approval))
        #expect(tracker.resolve(requestID: "srq-1") == .updated(runtimeID: "rt"))
        _ = tracker.apply(.approval(approval), now: date)
        let completion = ToolCompletion(toolID: "c1", name: "terminal")
        _ = tracker.apply(event(.toolComplete(completion)), now: date)
        #expect(tracker.turn(runtimeID: "rt")?.request == nil)
    }

    @Test func aTurnFoundRunningCountsFromTheGatewaysStart() {
        var tracker = TurnTracker()
        let began = date.addingTimeInterval(-40)
        let info = GatewayEvent.Kind.sessionInfo(model: "m", provider: nil, running: true, turnStartedAt: began)
        #expect(tracker.apply(event(info), now: date) == .started(runtimeID: "rt"))
        #expect(tracker.turn(runtimeID: "rt")?.startedAt == began, "not the moment this socket saw it")
    }

    @Test func theGatewaysStartMovesTheCountOfATurnThatWasSeenBeginning() {
        var tracker = TurnTracker()
        _ = tracker.apply(event(.messageStart(turnID: "t1")), now: date)
        #expect(tracker.turn(runtimeID: "rt")?.startedAt == date)
        let began = date.addingTimeInterval(-2)
        _ = tracker.apply(event(.sessionInfo(model: "m", provider: nil, running: true, turnStartedAt: began), seq: 5), now: date)
        #expect(tracker.turn(runtimeID: "rt")?.startedAt == began)
        // A clock ahead of this device's never counts a start in the future.
        tracker.anchor(runtimeID: "rt", startedAt: date.addingTimeInterval(9), now: date)
        #expect(tracker.turn(runtimeID: "rt")?.startedAt == date)
        // Another turn's session.info heartbeat without a start changes nothing.
        _ = tracker.apply(event(.sessionInfo(model: "m", provider: nil, running: true), seq: 6), now: date.addingTimeInterval(3))
        #expect(tracker.turn(runtimeID: "rt")?.startedAt == date)
    }
}
