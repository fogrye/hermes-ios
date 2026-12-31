import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Pictures go over HTTP (`DashboardServicing.uploadImage`), not as one WebSocket frame: the server closes a socket that
/// stays silent for a minute behind one, and a weak uplink needs longer than that.
@MainActor
@Suite("Chat picture uploads")
struct ChatUploadTests {
    private let stored = HostImage(path: "/h/cache/images/x.jpg", mime: "image/jpeg")

    private func harness(_ answers: [Result<HostImage, any Error>], gate: AsyncGate? = nil) async -> ChatHarness {
        let harness = ChatHarness(target: .newChat(profile: nil), configure: { dashboard, _ in
            dashboard.update { $0.imageUploads = answers; $0.imageUploadGate = gate }
        })
        await harness.start()
        return harness
    }

    private func send(_ harness: ChatHarness) {
        harness.model.composer.add(Fixture.image("a.jpg"))
        harness.model.send()
    }

    private func uploads(_ harness: ChatHarness) -> Int {
        harness.dashboard.calls.count { $0.hasPrefix("uploadImage(") }
    }

    @Test("a picture is uploaded over HTTP and named in the submit, never sent as a frame")
    func overHTTP() async {
        let harness = await harness([.success(stored)])
        defer { harness.stop() }
        send(harness)
        #expect(await harness.waitForCall("submit("))
        let calls = harness.sendCalls.filter { !$0.hasPrefix("create") }
        #expect(calls.first == "attachUploadedImage(rt1,/h/cache/images/x.jpg,image/jpeg)")
        #expect(!harness.gateway.calls.contains { $0.hasPrefix("attachImage(") })
    }

    @Test("an upload the network dropped is tried again, and the message is sent once")
    func droppedUploadIsTriedAgain() async {
        let harness = await harness([.failure(DashboardError.unreachable("lost")), .success(stored)])
        defer { harness.stop() }
        send(harness)
        #expect(await harness.waitForCall("submit("))
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        #expect(uploads(harness) == 2)
        #expect(harness.gateway.calls.count { $0.hasPrefix("submit(") } == 1)
    }

    @Test("Retry after a submit that failed does not upload the picture again")
    func retryReusesTheUpload() async throws {
        let harness = await harness([.success(stored)])
        defer { harness.stop() }
        harness.gateway.update { $0.submitResult = .failure(GatewayError.notConnected) }
        send(harness)
        #expect(await eventually { if case .failed = harness.model.lastUserDelivery { true } else { false } })
        harness.gateway.update { $0.submitResult = .success(SubmitReceipt(status: .streaming, userRowID: 7)) }
        harness.model.retry(messageID: try #require(harness.model.transcript.lastUser?.id))
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        #expect(uploads(harness) == 1)
    }

    @Test("while the picture goes out the status line says so, with how far it is")
    func showsProgress() async {
        let gate = AsyncGate()
        let harness = await harness([.success(stored)], gate: gate)
        defer { harness.stop() }
        send(harness)
        #expect(await eventually { harness.model.statusLabel == "Uploading picture… 50%" })
        #expect(harness.model.showsStatusLine)
        gate.open()
        #expect(await eventually { harness.model.lastUserDelivery == .sent })
        #expect(!harness.model.statusLabel.hasPrefix("Uploading"))
    }
}
