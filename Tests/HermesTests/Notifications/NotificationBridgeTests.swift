import Foundation
import HermesCore
import Testing
@testable import Hermes

/// A notification's buttons through the composition root: the app is launched for the response, the stored account signs in,
/// and the session's answerer answers on the gateway (`NotificationActionBridge`).
@Suite("Notification action bridge")
@MainActor
struct NotificationActionBridgeTests {
    private func request() -> ServerRequest {
        .approval(ApprovalRequest(
            id: "srq-1", sessionID: "rt1", command: "chmod o+w notes.txt", description: "world/other-writable permissions",
            choices: [.once, .session, .deny], toolName: "terminal"
        ))
    }

    private func payload(server: String?) -> NotificationPayload {
        NotificationPayload(event: .needsInput, session: "stored1", profile: nil, server: server, url: nil, kind: "approval")
    }

    @Test func aButtonLaunchesTheAppSignsInAndAnswersOnTheGateway() async throws {
        let h = AppModelTests.Harness(storedAccount: FakeAuth.account, sleeper: ManualSleeper())
        h.gateway.update { $0.resumeOpenRequests = [request()] }
        // Nothing has launched the model yet: the response is what does.
        #expect(h.session == nil)
        let serverID = ServerCache.digest(server: FakeAuth.account.server.description)
        await NotificationActionBridge.handle(.allowOnce, payload: payload(server: serverID), model: h.model)
        let session = try #require(h.session)
        #expect(session.serverID == serverID)
        #expect(h.gateway.state.withLock { $0.approvalAnswers.map { "\($0.id):\($0.choice.rawValue)" } } == ["srq-1:once"])
        await session.end()
    }

    @Test func aNotificationOfAnotherServerIsNotAnsweredHere() async throws {
        let h = AppModelTests.Harness(storedAccount: FakeAuth.account, sleeper: ManualSleeper())
        h.gateway.update { $0.resumeOpenRequests = [request()] }
        await NotificationActionBridge.handle(.deny, payload: payload(server: "another-server"), model: h.model)
        #expect(h.gateway.state.withLock { $0.approvalAnswers.isEmpty })
        await h.session?.end()
    }

    @Test func nobodySignedInAnswersNothing() async {
        let h = AppModelTests.Harness()
        await NotificationActionBridge.handle(.deny, payload: payload(server: nil), model: h.model)
        #expect(h.gateway.state.withLock { $0.approvalAnswers.isEmpty } && h.gateway.calls.isEmpty)
    }

    @Test func aNotificationWithoutAServerIdIsTakenForTheCurrentOne() async throws {
        let h = AppModelTests.Harness(storedAccount: FakeAuth.account, sleeper: ManualSleeper())
        h.gateway.update { $0.resumeOpenRequests = [request()] }
        await NotificationActionBridge.handle(.deny, payload: payload(server: nil), model: h.model)
        #expect(h.gateway.state.withLock { $0.approvalAnswers.map(\.choice) } == [.deny])
        await h.session?.end()
    }

    @Test func theChatInFrontOfTheSignedInSessionSuppressesItsNotification() async throws {
        let h = AppModelTests.Harness(storedAccount: FakeAuth.account, sleeper: ManualSleeper())
        let router = NotificationRouter()
        NotificationActionBridge.install(model: h.model, router: router)
        #expect(router.presentation(for: payload(server: nil)) == [.banner, .list, .sound, .badge], "nobody is signed in yet")
        await h.model.launch()
        let session = try #require(h.session)
        final class Screen { var id: String? = "stored1" }
        let screen = Screen()
        session.openChats.shown(screen) { [weak screen] in screen?.id }
        #expect(router.presentation(for: payload(server: session.serverID)).isEmpty)
        #expect(router.presentation(for: payload(server: nil)).isEmpty)
        #expect(router.presentation(for: payload(server: "another-server")) == [.banner, .list, .sound, .badge])
        var other = payload(server: session.serverID)
        other.session = "stored2"
        #expect(router.presentation(for: other) == [.banner, .list, .sound, .badge])
        session.openChats.hidden(screen)
        #expect(router.presentation(for: payload(server: nil)) == [.banner, .list, .sound, .badge])
        await session.end()
    }

    @Test func anAnswerThroughTheRouterReachesTheGateway() async throws {
        let h = AppModelTests.Harness(storedAccount: FakeAuth.account, sleeper: ManualSleeper())
        h.gateway.update { $0.resumeOpenRequests = [request()] }
        let router = NotificationRouter()
        NotificationActionBridge.install(model: h.model, router: router)
        await router.handle(.deny, payload: payload(server: nil))
        #expect(h.gateway.state.withLock { $0.approvalAnswers.map(\.choice) } == [.deny])
        #expect(router.pending == nil)
        await h.session?.end()
    }
}
