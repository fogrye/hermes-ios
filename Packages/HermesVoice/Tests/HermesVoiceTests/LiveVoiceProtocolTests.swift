import Foundation
import HermesCore
import Testing
@testable import HermesVoice

struct LiveVoiceProtocolTests {
    // MARK: delegationPrompt (use-voice-live-conversation.test.ts)

    @Test func delegationSendsLatestUserWordsAsPromptAndTheExchangeAsContext() {
        let result = LiveVoiceProtocol.delegationPrompt([
            LiveTranscriptFragment(speaker: .assistant, text: "Hi, how ", startMs: 0, endMs: 1000),
            LiveTranscriptFragment(speaker: .assistant, text: "can I help?", startMs: 1000, endMs: 1500),
            LiveTranscriptFragment(speaker: .user, text: "What is ", startMs: 1500, endMs: 2500),
            LiveTranscriptFragment(speaker: .user, text: "the weather in Paris?", startMs: 2500, endMs: 3200)
        ])
        #expect(result.prompt == "What is the weather in Paris?")
        #expect(result.context.contains("Voice assistant: Hi, how can I help?"))
        #expect(result.context.contains("User: What is the weather in Paris?"))
    }

    @Test func delegationWithoutUserWordsFallsBackToTheTranscriptTail() {
        let result = LiveVoiceProtocol.delegationPrompt([LiveTranscriptFragment(speaker: .assistant, text: "Hello there")])
        #expect(result.prompt == "Voice assistant: Hello there")
    }

    // MARK: chunkForCommentary

    @Test func longReplyIsSplitIntoVendorSizedChunksOnSentenceBoundaries() {
        let sentence = "This is a sentence about the result. "
        let text = String(repeating: sentence, count: 80)
        let chunks = LiveVoiceProtocol.chunkForCommentary(text, limit: 400)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.count <= 400 })
        #expect(chunks.allSatisfy { $0.hasSuffix(".") })
        #expect(chunks.joined(separator: " ") == text.trimmingCharacters(in: .whitespaces))
    }

    @Test func chunkingKeepsShortTextAndSplitsOverlongSentencesHard() {
        #expect(LiveVoiceProtocol.chunkForCommentary("  a \n b ") == ["a b"])
        #expect(LiveVoiceProtocol.chunkForCommentary("   ").isEmpty)
        let long = String(repeating: "x", count: 25)
        #expect(LiveVoiceProtocol.chunkForCommentary(long, limit: 10) == ["xxxxxxxxxx", "xxxxxxxxxx", "xxxxx"])
    }

    // MARK: toLiveHistory

    @Test func historySeedsTheMostRecentTurnsWithinBudget() {
        let turns = (0..<40).map { index in
            VoiceLiveHistoryMessage(role: index.isMultiple(of: 2) ? .user : .assistant, text: "turn \(index)")
        }
        var tuning = VoiceTuning()
        tuning.liveHistoryMaxMessages = 6
        let history = LiveVoiceProtocol.toLiveHistory(turns, tuning: tuning)
        #expect(history.count == 6)
        #expect(history.last?.text == "turn 39")
        #expect(history.first?.role == .user)
        #expect(history.first?.text == "turn 34")
    }

    @Test func historyCollapsesCutsAndStopsAtTheCharacterBudget() {
        var tuning = VoiceTuning()
        tuning.liveHistoryMaxChars = 20
        tuning.liveHistoryMessageChars = 12
        let history = LiveVoiceProtocol.toLiveHistory([
            VoiceLiveHistoryMessage(role: .user, text: "too old to fit anymore"),
            VoiceLiveHistoryMessage(role: .assistant, text: "  \n  "),
            VoiceLiveHistoryMessage(role: .user, text: "a  b\n\nc"),
            VoiceLiveHistoryMessage(role: .assistant, text: "0123456789abcdef")
        ], tuning: tuning)
        #expect(history.map(\.text) == ["a b c", "0123456789ab"])
    }

    // MARK: decoding

    @Test func decodesTheInboundEvents() {
        #expect(LiveVoiceProtocol.decode(#"{"type":"session.started","session":{"id":"s9"}}"#) == .sessionStarted(id: "s9"))
        #expect(
            LiveVoiceProtocol.decode(#"{"type":"session.input_transcript.delta","delta":"hi","start_ms":5,"end_ms":9}"#)
                == .transcript(LiveTranscriptFragment(speaker: .user, text: "hi", startMs: 5, endMs: 9))
        )
        #expect(
            LiveVoiceProtocol.decode(#"{"type":"session.output_transcript.delta","delta":"yo"}"#)
                == .transcript(LiveTranscriptFragment(speaker: .assistant, text: "yo", startMs: 0, endMs: 0))
        )
        #expect(
            LiveVoiceProtocol.decode(#"{"type":"session.delegation.created","delegation":{"id":"d1"}}"#) == .delegationCreated(id: "d1")
        )
        #expect(
            LiveVoiceProtocol.decode(#"{"type":"session.closed","reason":"quota","usage":{"seconds":12.4}}"#)
                == .sessionClosed(reason: "quota", usageSeconds: 12.4)
        )
        #expect(LiveVoiceProtocol.decode(#"{"type":"session.closed"}"#) == .sessionClosed(reason: "closed", usageSeconds: nil))
        #expect(LiveVoiceProtocol.decode(#"{"type":"error","error":{"code":"x","message":"boom"}}"#) == .error(message: "boom"))
        #expect(LiveVoiceProtocol.decode(#"{"type":"error"}"#) == .error(message: "GPT-Live error"))
    }

    @Test func ignoresUnknownMalformedAndExpectedNoiseEvents() {
        #expect(LiveVoiceProtocol.decode(#"{"type":"response.audio.delta"}"#) == nil)
        #expect(LiveVoiceProtocol.decode("not json") == nil)
        #expect(LiveVoiceProtocol.decode(#"{"type":"session.delegation.created"}"#) == nil)
        #expect(LiveVoiceProtocol.decode(#"{"type":"error","error":{"code":"context_injection_incomplete","message":"late"}}"#) == nil)
    }

    // MARK: encoding

    private func object(_ raw: String?) throws -> [String: Any] {
        let text = try #require(raw)
        let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try #require(parsed as? [String: Any])
    }

    @Test func encodesOutboundEventsWithASharedCounter() throws {
        var encoder = LiveEventEncoder()
        let think = try object(encoder.think(delegationID: "d1", content: "  Hermes   is\nworking "))
        #expect(think["type"] as? String == "session.thinking.append")
        #expect(think["content"] as? String == "Hermes is working")
        #expect(think["delegation_id"] as? String == "d1")
        #expect(think["event_id"] as? String == "think_1")

        let say = try object(encoder.speak(delegationID: "d1", content: "Done.").first)
        #expect(say["type"] as? String == "session.commentary.append")
        #expect(say["event_id"] as? String == "say_2")

        let instruct = try object(encoder.instruct("  Respond now.  "))
        #expect(instruct["type"] as? String == "session.instructions.append")
        #expect(instruct["delegation_id"] is NSNull)
        #expect(instruct["event_id"] as? String == "instr_3")

        let mute = try object(encoder.mute(true))
        #expect(mute["type"] as? String == "session.input_audio.mute")
        #expect(mute["event_id"] as? String == "mute_4")
        let unmute = try object(encoder.mute(false))
        #expect(unmute["type"] as? String == "session.input_audio.unmute")
        #expect(unmute["event_id"] as? String == "unmute_5")
        #expect(try object(LiveEventEncoder.closeEvent)["type"] as? String == "session.close")
    }

    @Test func blankContentIsNotSentAndLongContentIsCutToTheLimit() throws {
        var encoder = LiveEventEncoder(limit: 20)
        #expect(encoder.think(delegationID: nil, content: "  \n ") == nil)
        #expect(encoder.instruct("   ") == nil)
        #expect(encoder.speak(delegationID: nil, content: " ").isEmpty)
        let think = try object(encoder.think(delegationID: nil, content: String(repeating: "a", count: 50)))
        #expect((think["content"] as? String)?.count == 20)
        #expect(think["delegation_id"] is NSNull)
        #expect(encoder.counter == 1)
    }

    // MARK: ended message

    @Test func endedMessageNamesOurReasonsAndPassesServerReasonsThrough() {
        #expect(LiveVoiceProtocol.endedMessage(reason: "connection_lost", usageSeconds: 127) == "The connection was lost. (127s)")
        #expect(LiveVoiceProtocol.endedMessage(reason: "quota_exhausted", usageSeconds: 12) == "quota_exhausted (12s)")
        #expect(LiveVoiceProtocol.endedMessage(reason: "closed", usageSeconds: nil) == "The voice session ended.")
        #expect(LiveVoiceProtocol.endedMessage(reason: "  ", usageSeconds: 3.6) == "The voice session ended. (4s)")
    }
}

struct LiveTranscriptBufferTests {
    @Test func bufferIsTrimmedFromMaxToKeepWhenExceeded() {
        var buffer = LiveTranscriptBuffer()
        for index in 0...2000 {
            buffer.append(LiveTranscriptFragment(speaker: .user, text: "\(index)", endMs: index))
        }
        #expect(buffer.fragments.count == 1500)
        #expect(buffer.fragments.first?.text == "501")
        #expect(buffer.fragments.last?.text == "2000")
    }

    @Test func contextWindowIsBoundedByTimeAndCount() {
        var buffer = LiveTranscriptBuffer()
        buffer.append(LiveTranscriptFragment(speaker: .user, text: "old", endMs: 0))
        buffer.append(LiveTranscriptFragment(speaker: .user, text: "edge", endMs: 100_000))
        buffer.append(LiveTranscriptFragment(speaker: .assistant, text: "new", endMs: 400_000))
        #expect(buffer.contextWindow().map(\.text) == ["edge", "new"])

        var crowded = LiveTranscriptBuffer()
        for index in 0..<100 {
            crowded.append(LiveTranscriptFragment(speaker: .user, text: "\(index)", endMs: 1000 + index))
        }
        let window = crowded.contextWindow()
        #expect(window.count == 80)
        #expect(window.last?.text == "99")
        #expect(LiveTranscriptBuffer().contextWindow().isEmpty)
    }

    @Test func userRunIsTheUsersLatestWordsWhateverTheVoiceSaidAfter() {
        var buffer = LiveTranscriptBuffer()
        #expect(buffer.userRun.isEmpty)
        buffer.append(LiveTranscriptFragment(speaker: .assistant, text: "Hello"))
        #expect(buffer.userRun.isEmpty)
        buffer.append(LiveTranscriptFragment(speaker: .user, text: " What is "))
        buffer.append(LiveTranscriptFragment(speaker: .user, text: "this? "))
        #expect(buffer.userRun == "What is this?")
        buffer.append(LiveTranscriptFragment(speaker: .assistant, text: "A test."))
        #expect(buffer.userRun == "What is this?")
        buffer.append(LiveTranscriptFragment(speaker: .user, text: "Again"))
        #expect(buffer.userRun == "Again")
    }
}
