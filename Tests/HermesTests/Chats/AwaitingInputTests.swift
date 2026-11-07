import Foundation
import HermesCore
import Testing
@testable import Hermes

/// "Needs your input": which chats wait for an approval/clarify answer, from pushed requests, `open_requests` of a
/// resume and the server's `session.active_list`.
@MainActor
struct AwaitingInputTests {
    /// `ManualSleeper` parks the poll timer; the refresh coalescer's zero-length wait passes at once.
    private func make() -> (AwaitingInput, FakeGateway, ManualSleeper) {
        let gateway = FakeGateway()
        let sleeper = ManualSleeper()
        let sleep: Sleep = { duration in
            if duration > .zero { try await sleeper.sleep(duration) }
        }
        let tracker = AwaitingInput(gateway: gateway, sleep: sleep, pollInterval: .seconds(6))
        return (tracker, gateway, sleeper)
    }

    private func approval(_ id: String = "srq-1", runtime: String = "rt1", queueID: String? = "q1") -> ServerRequest {
        .approval(ApprovalRequest(
            id: id, sessionID: runtime, command: "chmod -R 777 x", description: "d", choices: [.once, .deny], toolName: nil,
            approvalRequestID: queueID
        ))
    }

    private func clarify(_ id: String = "srq-2", runtime: String = "rt1") -> ServerRequest {
        .clarify(ClarifyRequest(id: id, sessionID: runtime, questions: []))
    }

    private func active(_ runtime: String, _ stored: String, _ status: String) -> ActiveSession {
        ActiveSession(runtimeID: runtime, storedID: stored, status: status)
    }

    // MARK: server list (sessions this socket is not attached to)

    @Test func aWaitingSessionOfTheServerListIsMarkedAndClearsWhenItStopsWaiting() async {
        let (tracker, gateway, sleeper) = make()
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "waiting"), active("rt2", "stored2", "working")] }
        tracker.start()
        #expect(await eventually { tracker.storedIDs == ["stored1"] })
        #expect(tracker.count == 1)
        #expect(tracker.isAwaiting("stored1"))
        #expect(!tracker.isAwaiting("stored2"))

        gateway.update { $0.activeSessions = [active("rt1", "stored1", "idle")] }
        #expect(await eventually { sleeper.pendingCount == 1 })
        sleeper.releaseAll()
        #expect(await eventually { tracker.storedIDs.isEmpty })
        tracker.stop()
    }

    @Test func aFailedListRequestKeepsWhatIsKnown() async {
        let (tracker, gateway, sleeper) = make()
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "waiting")] }
        tracker.start()
        #expect(await eventually { tracker.count == 1 })
        gateway.update { $0.activeSessionsError = GatewayError.notConnected }
        #expect(await eventually { sleeper.pendingCount == 1 })
        sleeper.releaseAll()
        #expect(await eventually { gateway.calls.filter { $0 == "activeSessions" }.count == 2 })
        await drainMainActor()
        #expect(tracker.storedIDs == ["stored1"])
        tracker.stop()
    }

    // MARK: pushed requests

    @Test func aPushedRequestOfAnUnmappedSessionAsksTheServerWhichChatItIs() async {
        let (tracker, gateway, _) = make()
        tracker.start()
        #expect(await eventually { gateway.calls.contains("activeSessions") })
        gateway.update { $0.activeSessions = [active("rt9", "stored9", "waiting")] }
        gateway.request(approval("srq-9", runtime: "rt9", queueID: "q9"))
        #expect(await eventually { tracker.storedIDs == ["stored9"] })
        tracker.stop()
    }

    @Test func requestCancelWithdrawsTheMarker() async {
        let (tracker, gateway, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [])
        tracker.start()
        gateway.request(approval())
        #expect(await eventually { tracker.isAwaiting("stored1") })
        gateway.emit(GatewayEvent(sessionID: "rt1", kind: .requestCancelled(requestID: "srq-1")))
        #expect(await eventually { !tracker.isAwaiting("stored1") })
        tracker.stop()
    }

    @Test func approvalCancelledMatchesTheQueueIDAndAnEmptyListWithdrawsOnlyApprovals() async {
        let (tracker, gateway, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [])
        tracker.replace(runtimeID: "rt2", storedID: "stored2", with: [])
        tracker.start()
        gateway.request(approval("srq-1", runtime: "rt1", queueID: "q1"))
        gateway.request(clarify("srq-2", runtime: "rt2"))
        #expect(await eventually { tracker.storedIDs == ["stored1", "stored2"] })

        gateway.emit(GatewayEvent(sessionID: "rt1", kind: .approvalCancelled(requestIDs: ["q1"])))
        #expect(await eventually { tracker.storedIDs == ["stored2"] })

        gateway.request(approval("srq-3", runtime: "rt1", queueID: "q3"))
        #expect(await eventually { tracker.storedIDs == ["stored1", "stored2"] })
        gateway.emit(GatewayEvent(sessionID: "rt1", kind: .approvalCancelled(requestIDs: [])))
        #expect(await eventually { tracker.storedIDs == ["stored2"] }, "an empty list withdraws approvals, never clarify")
        tracker.stop()
    }

    @Test func aFinishedTurnCannotStillWait() async {
        let (tracker, gateway, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [])
        tracker.start()
        gateway.request(approval())
        #expect(await eventually { tracker.isAwaiting("stored1") })
        let done = MessageCompletion(text: "ok", status: .complete)
        gateway.emit(GatewayEvent(sessionID: "rt1", kind: .messageComplete(done)))
        #expect(await eventually { !tracker.isAwaiting("stored1") })
        tracker.stop()
    }

    // MARK: chat screen

    @Test func openRequestsOfAResumeReplaceWhatWasKnownAndAnAnswerClearsIt() async {
        let (tracker, _, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [approval("srq-1"), clarify("srq-2")])
        #expect(tracker.storedIDs == ["stored1"])

        tracker.resolve(requestID: "srq-1")
        #expect(tracker.isAwaiting("stored1"), "the clarify request still waits")
        tracker.resolve(requestID: "srq-2")
        #expect(!tracker.isAwaiting("stored1"))

        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [approval("srq-3")])
        #expect(tracker.isAwaiting("stored1"))
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [])
        #expect(!tracker.isAwaiting("stored1"), "a resume without open requests clears the chat")
    }

    @Test func anAnswerClearsTheServersFlagAtOnce() async {
        let (tracker, gateway, _) = make()
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "waiting")] }
        tracker.start()
        #expect(await eventually { tracker.count == 1 })
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [approval()])
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "working")] }
        tracker.resolve(requestID: "srq-1")
        #expect(!tracker.isAwaiting("stored1"), "no wait for the next poll")
        tracker.stop()
    }

    @Test func stoppingForgetsEverything() async {
        let (tracker, gateway, _) = make()
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "waiting")] }
        tracker.start()
        #expect(await eventually { tracker.count == 1 })
        tracker.stop()
        #expect(tracker.storedIDs.isEmpty)
    }

    // MARK: Lock Screen answers and the tab badges

    @Test func anAnswerFromTheLockScreenClearsAChatOnlyTheServerListKnew() async {
        let (tracker, gateway, _) = make()
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "waiting")] }
        tracker.start()
        #expect(await eventually { tracker.count == 1 })
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "working")] }
        tracker.answered(requestID: "srq-1", storedID: "stored1")
        #expect(tracker.storedIDs.isEmpty, "no wait for the next poll, and nothing tracked is needed")
        tracker.stop()
    }

    @Test func theForegroundReadingClearsARequestAnsweredWhileTheAppSlept() async {
        let (tracker, gateway, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "stored1", with: [approval()])
        #expect(tracker.storedIDs == ["stored1"])
        gateway.update { $0.activeSessions = [active("rt1", "stored1", "working")] }
        tracker.start()
        #expect(await eventually { tracker.storedIDs.isEmpty }, "the Lock Screen answered it; the list shows the chat working")
        tracker.stop()
    }

    @Test func aBotsWaitingChatBadgesTheBotsTabNotTheChatsTab() {
        let (tracker, _, _) = make()
        tracker.replace(runtimeID: "rt1", storedID: "chat", with: [approval("srq-1", runtime: "rt1")])
        tracker.replace(runtimeID: "rt2", storedID: "botchat", with: [approval("srq-2", runtime: "rt2", queueID: "q2")])
        #expect(tracker.badges(botSessionIDs: ["botchat"]) == (chats: 1, bots: 1))
        #expect(tracker.badges(botSessionIDs: []) == (chats: 2, bots: 0))
    }

    @Test func aChatRemembersTheProfileItWasOpenedUnder() {
        let (tracker, _, _) = make()
        #expect(tracker.knownProfile(forStored: "s") == nil)
        tracker.learn(storedID: "s", profile: "shopper")
        tracker.learn(storedID: "d", profile: nil)
        #expect(tracker.knownProfile(forStored: "s") == .some("shopper"))
        #expect(tracker.knownProfile(forStored: "d") == .some(nil))
    }
}
