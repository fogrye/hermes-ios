import Foundation
import HermesCore
import Testing

@testable import HermesVoice

/// What the bar shows of the user's words: live partials, the kept final text, and what a dropped utterance leaves behind.
@MainActor
struct VoiceConversationUserTextTests {
    /// One finished exchange: "first" was said, the reply was spoken, the conversation listens again.
    private func listeningAfterAReply() async -> ConvRig {
        let rig = ConvRig()
        await rig.startListening()
        await rig.submitTurn("first")
        rig.host.isTurnRunning = false
        rig.session?.emit(.finished)
        _ = await rig.waitFor(.listening)
        _ = await rig.waitForUtterance(count: 2)
        return rig
    }

    @Test func theFinalTextReplacesTheLiveWordsAndStaysThroughThinking() async {
        let rig = ConvRig()
        await rig.startListening()
        rig.conversation.handle(.partial("hello th"))
        #expect(rig.conversation.userText == "hello th")
        #expect(rig.conversation.hasHeardSpeech)
        await rig.utter("hello there")
        #expect(await rig.waitFor(.thinking))
        #expect(rig.conversation.userText == "hello there")
        #expect(!rig.conversation.hasHeardSpeech || rig.phase == .thinking)
        await rig.teardown()
    }

    @Test func theKeptTextStaysWhenListeningAgainUntilTheNextWordsReplaceIt() async {
        let rig = await listeningAfterAReply()
        #expect(rig.conversation.userText == "first")
        // The kept text is not speech in the new utterance: "Send now" stays off.
        #expect(!rig.conversation.hasHeardSpeech)
        rig.conversation.handle(.partial("and"))
        #expect(rig.conversation.userText == "and")
        #expect(rig.conversation.hasHeardSpeech)
        await rig.teardown()
    }

    @Test func anEmptyTranscriptBringsTheKeptTextBack() async {
        let rig = await listeningAfterAReply()
        rig.conversation.handle(.partial("mumble"))
        #expect(rig.conversation.userText == "mumble")
        await rig.utter("")
        #expect(await rig.waitFor(.listening))
        #expect(rig.conversation.userText == "first")
        await rig.teardown()
    }

    @Test func aRestartedUtteranceBringsTheKeptTextBack() async {
        let rig = await listeningAfterAReply()
        rig.conversation.handle(.partial("mumble"))
        rig.conversation.handle(.idleRestart)
        #expect(rig.conversation.userText == "first")
        await rig.teardown()
    }

    @Test func aTranscriptThatEchoesTheReplyBringsTheKeptTextBack() async {
        let rig = ConvRig()
        await rig.startListening()
        await rig.submitTurn("first")
        rig.host.segments = [VoiceReplySegment(id: "a", text: "The quick brown fox jumps over the lazy dog.", isStreaming: true)]
        await rig.tick()
        rig.session?.emit(.audio(pcm: Data([1, 0]), sampleRate: 24000))
        _ = await rig.waitFor(.speaking)
        rig.conversation.handle(.bargeIn(duringPlayback: true))
        #expect(await rig.waitForUtterance(count: 2))
        rig.conversation.handle(.partial("the quick brown fox"))
        #expect(rig.conversation.userText == "the quick brown fox")
        await rig.utter("the quick brown fox jumps over the lazy dog")
        #expect(await rig.waitForUtterance(count: 3))
        #expect(rig.host.submits.count == 1)
        #expect(rig.conversation.userText == "first")
        await rig.teardown()
    }

    @Test func mutingDiscardsTheOpenWordsAndShowsNoLevel() async {
        let rig = await listeningAfterAReply()
        rig.conversation.handle(.partial("half a sentence"))
        rig.conversation.handle(.level(0.5))
        #expect(rig.conversation.levels.input == 0.5)
        rig.conversation.setMuted(true)
        #expect(rig.conversation.userText == "first")
        #expect(!rig.conversation.hasHeardSpeech)
        #expect(rig.conversation.levels.input == 0)
        // A report that was already on its way when the microphone was muted.
        rig.conversation.handle(.level(0.7))
        #expect(rig.conversation.levels.input == 0)
        await rig.teardown()
    }

    @Test func endingClearsTheText() async {
        let rig = await listeningAfterAReply()
        await rig.conversation.end()
        #expect(rig.conversation.userText.isEmpty)
        await rig.teardown()
    }
}
