import Foundation
import HermesCore
import Testing
@testable import HermesVoice

struct SpeakStreamTests {
    private func speech(
        _ service: StreamFakeService = StreamFakeService(),
        make: @escaping @Sendable (Int) -> StreamFakeSocket
    ) -> (ServerStreamSpeech, StreamFakeSockets) {
        let sockets = StreamFakeSockets(make: make)
        return (ServerStreamSpeech(service: service, sockets: sockets, profile: nil), sockets)
    }

    @Test func textGoesOutAndAudioComesBack() async {
        let (speaker, sockets) = speech { _ in
            StreamFakeSocket(inbox: [
                streamText(#"{"type":"start","sample_rate":22050,"channels":1}"#),
                streamData(8),
                streamData(4),
                streamText(#"{"type":"end"}"#),
            ])
        }
        let session = await speaker.begin()
        await session.append("Hello there. ")
        await session.append("")
        await session.append("More.")
        await session.finish()
        let events = await streamCollect(session)
        #expect(events == ["audio:8@22050", "audio:4@22050", "finished"])
        #expect(sockets.sockets[0].sentTexts == [#"{"text":"Hello there. "}"#, #"{"text":"More."}"#, #"{"done":true}"#])
    }

    @Test func rateDefaultsWhenNoStartFrame() async {
        let (speaker, _) = speech { _ in StreamFakeSocket(inbox: [streamData(6), streamText(#"{"type":"end"}"#)]) }
        let events = await streamCollect(await speaker.begin())
        #expect(events == ["audio:6@24000", "finished"])
    }

    @Test func fallbackFrameFailsBeforeAudio() async {
        let (speaker, _) = speech { _ in StreamFakeSocket(inbox: [streamText(#"{"type":"fallback"}"#)]) }
        #expect(await streamCollect(await speaker.begin()) == ["failed:true"])
    }

    @Test func socketLostAfterAudioIsNotBeforeAudio() async {
        let (speaker, _) = speech { _ in StreamFakeSocket(inbox: [streamData(4), .failure(VoiceSocketError.closed)]) }
        #expect(await streamCollect(await speaker.begin()) == ["audio:4@24000", "failed:false"])
    }

    @Test func socketLostBeforeAudio() async {
        let (speaker, _) = speech { _ in StreamFakeSocket(inbox: [.failure(VoiceSocketError.refused)]) }
        #expect(await streamCollect(await speaker.begin()) == ["failed:true"])
    }

    @Test func ticketFailureFailsBeforeAudioWithoutConnecting() async {
        let (speaker, sockets) = speech(StreamFakeService(requestError: StreamFakeError())) { _ in StreamFakeSocket() }
        #expect(await streamCollect(await speaker.begin()) == ["failed:true"])
        #expect(sockets.sockets.isEmpty)
    }

    @Test func stopSendsStopAndClosesWithoutFailure() async {
        let (speaker, sockets) = speech { _ in StreamFakeSocket() }
        let session = await speaker.begin()
        await session.append("Hi")
        await session.stop()
        await session.append("ignored")
        #expect(await streamCollect(session).isEmpty)
        let socket = sockets.sockets[0]
        #expect(socket.sentTexts == [#"{"text":"Hi"}"#, #"{"stop":true}"#])
        #expect(socket.isClosed)
    }

    @Test func prepareLeasesTheSpeechProvider() async {
        let service = StreamFakeService()
        let speaker = ServerStreamSpeech(service: service, sockets: StreamFakeSockets { _ in StreamFakeSocket() }, profile: nil)
        await speaker.prepare()
        #expect(service.leases == ["speech:ios:conversation:true"])
    }

    @Test func sentenceSpeechSpeaksEachSentenceInOrder() async {
        let service = StreamFakeService()
        let speaker = ServerSentenceSpeech(service: service, profile: nil, decode: { _ in (Data(count: 4), 16000) })
        let session = await speaker.begin()
        await session.append("This is the first sentence of the reply. This is the second sentence")
        await session.append(" of the reply.")
        await session.finish()
        let events = await streamCollect(session)
        #expect(events == ["audio:4@16000", "audio:4@16000", "finished"])
        #expect(service.spoken.count == 2)
    }

    @Test func sentenceSpeechReportsFirstFailureBeforeAudio() async {
        let service = StreamFakeService(speakAudio: { _ in throw StreamFakeError() })
        let speaker = ServerSentenceSpeech(service: service, profile: nil, decode: { _ in (Data(), 16000) })
        let session = await speaker.begin()
        await session.append("This sentence will never be spoken at all.")
        await session.finish()
        #expect(await streamCollect(session) == ["failed:true"])
    }
}
