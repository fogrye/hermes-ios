import Foundation
import HermesCore
import Testing

@testable import HermesNetworking

private func makeClient(_ credential: Credential = .sessionToken("tok"), transport: FakeHTTPTransport) -> DashboardClient {
    DashboardClient(
        account: Account(server: testServer, credential: credential, displayName: "Tester"), store: nil, transport: transport,
        now: { Date(timeIntervalSince1970: 1_800_000_000) }, onSessionExpired: {}
    )
}

private func jsonBody(_ recorded: FakeHTTPTransport.Recorded) throws -> [String: Any] {
    let data = try #require(recorded.request.httpBody)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("DashboardClient – voice")
struct DashboardClientVoiceTests {
    @Test func socketRequestCarriesTokenAndProfile() async throws {
        let transport = FakeHTTPTransport { _ in .empty(500) }
        let request = try await makeClient(transport: transport).voiceSocketRequest(.speak, profile: "ada")
        #expect(request.url?.absoluteString == "ws://127.0.0.1:9119/api/audio/speak-stream?token=tok&profile=ada")
        #expect(transport.requests.isEmpty)
    }

    @Test func socketRequestMintsATicketForBearerAccounts() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ticket":"T1","ttl_seconds":30}"#) }
        let credential = Credential.bearer(TokenSet(accessToken: "A", refreshToken: nil, expiresAt: nil, provider: "basic", userID: "u"))
        let request = try await makeClient(credential, transport: transport).voiceSocketRequest(.transcribe, profile: nil)
        #expect(request.url?.absoluteString == "ws://127.0.0.1:9119/api/audio/transcribe-stream?ticket=T1")
        #expect(transport.requests[0].path == "/api/auth/ws-ticket")
    }

    @Test func speakDecodesTheDataURL() async throws {
        let payload = Data([1, 2, 3, 4]).base64EncodedString()
        let transport = FakeHTTPTransport { _ in
            .json(#"{"ok":true,"data_url":"data:audio/mpeg;base64,\#(payload)","mime_type":"audio/mpeg","provider":"x"}"#)
        }
        let audio = try await makeClient(transport: transport).speak(text: "Hello", profile: nil)
        #expect(audio == SpokenAudio(data: Data([1, 2, 3, 4]), mimeType: "audio/mpeg"))
        let sent = transport.requests[0]
        #expect(sent.method == "POST")
        #expect(sent.path == "/api/audio/speak")
        #expect(sent.request.timeoutInterval == 120)
        #expect(try jsonBody(sent)["text"] as? String == "Hello")
    }

    @Test func speakWithoutAudioThrows() async {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"mime_type":"audio/mpeg"}"#) }
        await #expect(throws: DashboardError.decoding("speak: no audio")) {
            try await makeClient(transport: transport).speak(text: "Hello", profile: nil)
        }
    }

    @Test func leasesPostToTheirRoutes() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true}"#) }
        let client = makeClient(transport: transport)
        try await client.setSpeechLease("ios:conversation", active: true, profile: nil)
        try await client.setTranscriptionLease("ios:voice-input:1", active: false, profile: nil)
        #expect(transport.requests.map(\.path) == ["/api/audio/tts-lease", "/api/audio/stt-lease"])
        let body = try jsonBody(transport.requests[1])
        #expect(body["lease"] as? String == "ios:voice-input:1")
        #expect(body["active"] as? Bool == false)
    }

    @Test func statusDecodesAndMissingRouteMeansChained() async throws {
        let live = FakeHTTPTransport { _ in
            .json(#"{"ok":true,"mode":"gpt-live","available":true,"reason":null,"model":"m","voice":"v"}"#)
        }
        let status = try await makeClient(transport: live).voiceLiveStatus(profile: nil)
        #expect(status == VoiceLiveStatus(mode: .gptLive, available: true, reason: nil, model: "m", voice: "v"))

        let missing = FakeHTTPTransport { _ in .empty(404) }
        let fallback = try await makeClient(transport: missing).voiceLiveStatus(profile: nil)
        #expect(fallback.mode == .chained)
        #expect(!fallback.available)

        let unknown = FakeHTTPTransport { _ in .json(#"{"mode":"future","available":true}"#) }
        #expect(try await makeClient(transport: unknown).voiceLiveStatus(profile: nil).mode == .chained)
    }

    @Test func liveSessionSendsOfferAndHistoryUntouched() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(#"{"ok":true,"session":{"id":"s1"},"transport":{"type":"webrtc","sdp":"ANSWER\r\n"}}"#)
        }
        let offer = "v=0\r\no=- 1 2 IN IP4 0.0.0.0\r\n"
        let history = [
            VoiceLiveHistoryMessage(role: .user, text: "hi"), VoiceLiveHistoryMessage(role: .assistant, text: "hello"),
        ]
        let answer = try await makeClient(transport: transport).createVoiceLiveSession(sdpOffer: offer, history: history, profile: nil)
        #expect(answer == VoiceLiveAnswer(sessionID: "s1", sdp: "ANSWER\r\n"))
        let sent = transport.requests[0]
        #expect(sent.path == "/api/audio/voice-live/session")
        #expect(sent.request.timeoutInterval == 45)
        let body = try jsonBody(sent)
        #expect(body["sdp"] as? String == offer)
        let items = try #require(body["history"] as? [[String: Any]])
        let types = items.compactMap { ($0["content"] as? [[String: Any]])?.first?["type"] as? String }
        #expect(types == ["input_text", "output_text"])
        #expect(items.compactMap { $0["role"] as? String } == ["user", "assistant"])
    }

    @Test func geminiModeDecodes() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(#"{"ok":true,"selected":"auto","mode":"gemini-live","available":true,"model":"gemini-live","voice":"Kore"}"#)
        }
        let status = try await makeClient(transport: transport).voiceLiveStatus(profile: nil)
        #expect(status.mode == .geminiLive)
        #expect(status.available)
    }

    @Test func geminiSessionNamesTheEngineAndResumesWithoutHistory() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"ok":true,"engine":"gemini-live","token":"auth_tokens/abc","ws_url":"wss://g.test/ws","model":"m","voice":"Kore","#
                    + #""greeting":" Hey ","resumed":true}"#
            )
        }
        let client = makeClient(transport: transport)
        let history = [VoiceLiveHistoryMessage(role: .user, text: "hi")]
        let fresh = try await client.createGeminiLiveSession(GeminiLiveSessionRequest(history: history, noSearch: true), profile: "ada")
        #expect(fresh == GeminiLiveGrant(
            token: "auth_tokens/abc", webSocketURL: URL(string: "wss://g.test/ws")!, model: "m", voice: "Kore", greeting: "Hey",
            resumed: true
        ))
        let first = try jsonBody(transport.requests[0])
        #expect(transport.requests[0].path == "/api/audio/voice-live/session")
        #expect(transport.requests[0].query["profile"] == "ada")
        #expect(first["engine"] as? String == "gemini-live")
        #expect((first["history"] as? [[String: Any]])?.count == 1)
        #expect(first["no_search"] as? Bool == true)
        #expect(first["resume_handle"] == nil)

        _ = try await client.createGeminiLiveSession(GeminiLiveSessionRequest(history: history, resumeHandle: "h1"), profile: nil)
        let resumed = try jsonBody(transport.requests[1])
        #expect(resumed["resume_handle"] as? String == "h1")
        #expect(resumed["history"] == nil)
        #expect(resumed["no_search"] == nil)
    }

    @Test func geminiSessionWithoutTokenOrSecureSocketThrows() async {
        for json in [#"{"ok":true,"ws_url":"wss://g.test","model":"m"}"#, #"{"token":"t","ws_url":"http://g.test","model":"m"}"#] {
            let transport = FakeHTTPTransport { _ in .json(json) }
            await #expect(throws: DashboardError.self) {
                try await makeClient(transport: transport).createGeminiLiveSession(GeminiLiveSessionRequest(), profile: nil)
            }
        }
    }

    @Test func liveSessionWithoutAnswerThrows() async {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"session":{"id":"s1"}}"#) }
        await #expect(throws: DashboardError.self) {
            try await makeClient(transport: transport).createVoiceLiveSession(sdpOffer: "x", history: [], profile: nil)
        }
    }

    @Test(arguments: [
        (#"{"voice":{"stop_phrases":["stop"]}}"#, VoiceStopPhrases.builtIn),
        (#"{"voice":{}}"#, VoiceStopPhrases.builtIn),
        (#"{"memory":{}}"#, VoiceStopPhrases.builtIn),
        (#"{"voice":{"stop_phrases":[]}}"#, VoiceStopPhrases.disabled),
        (#"{"voice":{"stop_phrases":["halt","enough"]}}"#, VoiceStopPhrases.custom(["halt", "enough"])),
        (#"{"voice":{"stop_phrases":"halt"}}"#, VoiceStopPhrases.custom(["halt"])),
        (#"{"voice":"nonsense"}"#, VoiceStopPhrases.builtIn),
    ])
    func stopPhrasesMapping(json: String, expected: VoiceStopPhrases) async throws {
        let transport = FakeHTTPTransport { _ in .json(json) }
        let phrases = try await makeClient(transport: transport).voiceStopPhrases(profile: "ada")
        #expect(phrases == expected)
        #expect(transport.requests[0].path == "/api/config")
        #expect(transport.requests[0].query["profile"] == "ada")
    }

    @Test func stopPhrasesFailureIsBuiltIn() async throws {
        let transport = FakeHTTPTransport { _ in .empty(500) }
        #expect(try await makeClient(transport: transport).voiceStopPhrases(profile: nil) == .builtIn)
    }
}
