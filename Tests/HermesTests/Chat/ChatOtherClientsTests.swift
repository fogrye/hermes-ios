import Foundation
import HermesChat
import HermesCore
import Testing
import UIKit
@testable import Hermes

/// Another client writes to a chat that is open here: its message comes from the stored rows, its reply from the events.
@MainActor
@Suite("ChatViewModel – other clients")
struct ChatOtherClientsTests {
    private let photo = RawMessage(
        rowID: 3, role: .user, content: "look at this\n@image:/home/images/upload_a.png", timestamp: Date(timeIntervalSince1970: 100)
    )

    private func started() async -> ChatHarness {
        let harness = ChatHarness(target: .session(Fixture.summary()), history: Fixture.history())
        await harness.start()
        return harness
    }

    @Test("the turn another client started shows its message with the picture, in front of the streaming reply")
    func messageStartAdoptsTheMessage() async {
        let harness = await started()
        defer { harness.stop() }
        harness.dashboard.update { $0.recentMessagesResult = .success(Fixture.history() + [photo]) }

        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        harness.emit(.messageDelta(text: "Looking.", segment: 0, turnID: "t"), runtimeID: "rt-s1")

        // The message comes from the stored rows and the reply from the events: they arrive in either order, so wait for both.
        let shape = {
            harness.model.transcript.items.map { item -> String in
                switch item {
                case .user: "user"
                case .assistant: "assistant"
                default: "other"
                }
            }
        }
        #expect(await eventually { shape() == ["user", "assistant", "user", "assistant"] })
        #expect(harness.model.transcript.userTexts == ["List two fruits", "look at this"])
        #expect(harness.model.transcript.lastUser?.attachments.map(\.path) == ["/home/images/upload_a.png"])
        #expect(harness.dashboard.calls.contains("recentMessages(s1)"))
        #expect(harness.model.sendCount == 0, "nothing jumps: it is not a send")
    }

    @Test("a turn this device is sending asks nothing of the store")
    func ownTurnIsNotLookedUp() async {
        let harness = await started()
        defer { harness.stop() }
        // Hold the delivery: a turn that starts while the message is still being delivered is this device's own.
        let gate = AsyncGate()
        harness.gateway.update { $0.submitGate = gate }
        harness.model.composer.draft = "mine"
        harness.model.send()
        #expect(await harness.waitForCall("submit("))
        let handled = harness.gateway.handledEventCount
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.gateway.handledEventCount == handled + 1 })
        #expect(await eventually { harness.model.isRunning })
        await drainMainActor()
        #expect(!harness.dashboard.calls.contains { $0.hasPrefix("recentMessages") })
        gate.open()
    }

    @Test("sessions.changed while nothing runs finds a message another client sent and reloads the history")
    func sessionsChangedWhenIdle() async {
        let harness = await started()
        defer { harness.stop() }
        let rows = Fixture.history() + [photo]
        harness.dashboard.update { $0.recentMessagesResult = .success(rows); $0.messagesResult = .success(rows) }

        harness.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))

        #expect(await eventually { harness.model.transcript.userTexts == ["List two fruits", "look at this"] })
        #expect(harness.model.transcript.lastUser?.delivery == .sent)
    }

    @Test("sessions.changed while a turn runs here is not looked up, and an unchanged store changes nothing")
    func sessionsChangedIsQuietOtherwise() async {
        let harness = await started()
        defer { harness.stop() }
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.model.isRunning })
        // The start of the turn reads the store once (it cannot tell whose turn it is); wait for that read to settle.
        #expect(await eventually { harness.dashboard.calls.contains("recentMessages(s1)") && harness.model.otherClients.task == nil })
        let before = harness.dashboard.calls.filter { $0.hasPrefix("recentMessages") }.count
        harness.gateway.emit(GatewayEvent(sessionID: nil, kind: .sessionsChanged))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(harness.dashboard.calls.filter { $0.hasPrefix("recentMessages") }.count == before)

        harness.emit(.messageComplete(MessageCompletion(text: "done", status: .complete)), runtimeID: "rt-s1")
        #expect(await eventually { !harness.model.isRunning })
        harness.model.appBecameActive()
        #expect(await eventually { harness.dashboard.calls.contains("recentMessages(s1)") })
        #expect(harness.model.transcript.userTexts == ["List two fruits"])
    }

    @Test("a read of the stored rows that a rewind overtakes does not put back the turn the rewind dropped")
    func aRewindOvertakesTheRead() async {
        let harness = await started()
        defer { harness.stop() }
        let gate = AsyncGate()
        harness.dashboard.update { $0.recentMessagesGate = gate }
        harness.emit(.messageStart(turnID: "t"), runtimeID: "rt-s1")
        #expect(await eventually { harness.dashboard.calls.contains("recentMessages(s1)") }, "the read is under way, held")
        harness.emit(.messageComplete(MessageCompletion(text: "", status: .error, errorMessage: "Rate limited")), runtimeID: "rt-s1")
        #expect(await eventually { if case .notice? = harness.model.rows.last { true } else { false } })

        harness.model.retryLastTurn()
        #expect(await harness.waitForCall("rewind("))
        gate.open()
        #expect(await eventually { harness.model.otherClients.task == nil })
        #expect(harness.model.transcript.userTexts == ["List two fruits"], "the dropped turn is not another client's")
    }
}

/// A picture's load: a spinner, then the picture, or the reason and a retry; never nothing.
@MainActor
@Suite("PictureLoad")
struct PictureLoadTests {
    private let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }

    @Test("loading, then loaded; a cached picture is loaded from the first frame")
    func loads() async {
        let load = PictureLoad { [image] in Picture(image: image) }
        #expect(load.phase == .loading)
        await load.run()
        #expect(load.phase.image === image)
        #expect(PictureLoad(cached: Picture(image: image)) { throw CancellationError() }.phase.image === image)
    }

    @Test("a failure says why, and running again after it loads the picture")
    func failsThenRetries() async {
        let attempts = Counter()
        let load = PictureLoad { [image] in
            attempts.count += 1
            if attempts.count == 1 { throw DashboardError.notFound }
            return Picture(image: image)
        }
        await load.run()
        #expect(load.phase == .failed("The picture is no longer on the host."))
        await load.run()
        #expect(load.phase.image === image)
    }

    @Test("a load that is cancelled leaves the spinner for the next appearance")
    func cancelledStaysLoading() async {
        let load = PictureLoad { throw CancellationError() }
        await load.run()
        #expect(load.phase == .loading)
        let undecodable = PictureLoad { throw PictureLoadError.undecodable }
        await undecodable.run()
        #expect(undecodable.phase == .failed("This picture can't be shown."))
    }

    @Test("a thumbnail's box is the one it was first laid out in: the picture's proportions when known, else a square")
    func boxDoesNotChange() async {
        let loader = MediaImageLoader(dashboard: FakeDashboard())
        let remote = MessageAttachment(kind: .image, path: "/home/images/u.png", name: "u.png")
        #expect(loader.box(for: remote, maxSide: 220) == CGSize(width: 220, height: 220))
        #expect(loader.box(for: remote, maxSide: 220) == CGSize(width: 220, height: 220))
        let data = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).pngData { _ in }
        let local = MessageAttachment(kind: .image, path: "local:1", name: "l.png", localPreview: data)
        #expect(loader.box(for: local, maxSide: 220) == CGSize(width: 220, height: 110))
    }
}

private final class Counter: @unchecked Sendable { // only touched by the one test that owns it, one call at a time
    var count = 0
}
