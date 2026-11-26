import Foundation
import HermesCore
import Testing

@testable import HermesChat

@Suite("ChatTranscript – a turn that waits on its provider")
struct ChatTranscriptProviderWaitTests {
    private let base = Date(timeIntervalSince1970: 3_000_000)

    private func run(_ kinds: [GatewayEvent.Kind], from transcript: ChatTranscript = ChatTranscript(), seq: Int = 1) -> ChatTranscript {
        var transcript = transcript
        for (offset, kind) in kinds.enumerated() {
            transcript.apply(GatewayEvent(sessionID: "s", seq: seq + offset, kind: kind), at: base.addingTimeInterval(Double(offset)))
        }
        return transcript
    }

    private func delta(_ text: String?) -> GatewayEvent.Kind {
        .messageDelta(text: text, segment: 0, turnID: "t")
    }

    @Test("the gateway's retry notice stays while the provider stands still, whatever frames come between its retries")
    func sticky() {
        let notice = "⏳ waiting on provider — retrying in 3s (attempt 1/3)"
        var transcript = run([.messageStart(turnID: "t"), delta("Landscape check"), .thinkingStatus(text: notice)])
        #expect(transcript.providerWait == notice)
        // The gateway rewrites its notice between retries with empty frames and a spinner: the wait stays.
        transcript = run([.thinkingStatus(text: ""), .thinkingStatus(text: "(◔_◔) mulling...")], from: transcript, seq: 10)
        #expect(transcript.providerWait == notice)
        #expect(transcript.statusText == "(◔_◔) mulling...")
        transcript = run([.thinkingStatus(text: "⏳ waiting on provider — retrying in 6s (attempt 2/3)")], from: transcript, seq: 20)
        #expect(transcript.providerWait == "⏳ waiting on provider — retrying in 6s (attempt 2/3)")
        #expect(transcript.isRunning, "a turn that waits on its provider is still a running turn")
    }

    @Test("status.update's lifecycle notice about the provider is the same wait")
    func fromStatusUpdate() {
        let notice = "⏳ Provider temporarily unavailable — retrying automatically in 17s (cycle 1/5); send /stop to cancel"
        let transcript = run([.messageStart(turnID: "t"), .statusUpdate(kind: "lifecycle", text: notice)])
        #expect(transcript.providerWait == notice)
        let other = run([.messageStart(turnID: "t"), .statusUpdate(kind: "lifecycle", text: "Compacting context…")])
        #expect(other.providerWait == nil, "a status that is not a wait is not one")
    }

    @Test("progress, an end or an error finishes the wait; a quiet frame does not")
    func ends() {
        let notice = "⚠ rate limited — retrying"
        func waiting() -> ChatTranscript { run([.messageStart(turnID: "t"), .thinkingStatus(text: notice)]) }
        let tool = GatewayEvent.Kind.toolStart(ToolStart(toolID: "a", name: "terminal", context: nil, args: nil))
        let complete = GatewayEvent.Kind.messageComplete(
            MessageCompletion(text: "done", status: .complete, reasoning: nil, errorMessage: nil)
        )
        #expect(run([delta("")], from: waiting(), seq: 10).providerWait == notice, "an empty delta proves nothing")
        #expect(run([.reasoningDelta(text: "")], from: waiting(), seq: 10).providerWait == notice)
        #expect(run([delta("Hi")], from: waiting(), seq: 10).providerWait == nil)
        #expect(run([.reasoningDelta(text: "hm")], from: waiting(), seq: 10).providerWait == nil)
        #expect(run([tool], from: waiting(), seq: 10).providerWait == nil)
        #expect(run([complete], from: waiting(), seq: 10).providerWait == nil)
        #expect(run([.error(message: "boom")], from: waiting(), seq: 10).providerWait == nil)
        var stopped = waiting()
        stopped.setRunning(false, at: base.addingTimeInterval(30))
        #expect(stopped.providerWait == nil, "Stop ends the turn and its wait")
        #expect(run([.messageStart(turnID: "t2")], from: waiting(), seq: 10).providerWait == nil, "a new turn starts without it")
    }

    @Test("a wait notice outside a running turn is not shown")
    func needsARunningTurn() {
        #expect(run([.thinkingStatus(text: "⏳ waiting on provider — retrying in 3s")]).providerWait == nil)
    }
}
