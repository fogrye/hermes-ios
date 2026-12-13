import Foundation
import HermesChat
import HermesCore
import HermesGateway
import Testing

@testable import HermesNetworking

/// The audio routes and the voice prompt params against the throwaway dashboard of `scripts/test.sh live`
/// (a command TTS provider, no STT provider). Spends a model turn and creates a session, so it needs `HERMES_LIVE_TURN=1`.
@Suite("Live voice endpoints", .serialized, .timeLimit(.minutes(3)))
struct VoiceEndpointsLiveTests {
    private func makeDashboard() async throws -> DashboardClient {
        let configuration = try #require(LiveDashboardConfiguration.turn)
        let server = try ServerAddress.parse(configuration.baseURL)
        // A loopback dashboard behind `HERMES_DASHBOARD_PUBLIC_URL` redirects password sign-in to its public host, which
        // does not resolve here: `HERMES_LIVE_TOKEN` (the stack's deployment session token) signs in without it.
        let auth = AuthService()
        let account: Account
        if let token = ProcessInfo.processInfo.environment["HERMES_LIVE_TOKEN"], !token.isEmpty {
            account = try await auth.signInWithSessionToken(server: server, token: token)
        } else {
            account = try await auth.signInWithPassword(
                server: server, provider: "basic", username: configuration.username, password: configuration.password
            )
        }
        return DashboardClient(account: account, store: InMemoryAccountStore(), onSessionExpired: {})
    }

    /// Next frame of `task`, failing after `seconds` (the receive is cancelled by the timeout).
    private func receive(
        _ task: URLSessionWebSocketTask, seconds: Double = 10
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask { try await task.receive() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw GatewayError.timeout(method: "voice socket receive")
            }
            defer { group.cancelAll() }
            return try #require(try await group.next())
        }
    }

    private func json(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private func openSocket(_ dashboard: DashboardClient, _ kind: VoiceSocketKind) async throws -> URLSessionWebSocketTask {
        let request = try await dashboard.voiceSocketRequest(kind, profile: nil)
        let task = URLSession(configuration: .ephemeral).webSocketTask(with: request)
        task.resume()
        return task
    }

    @Test("voice-live status of a stock server is chained", .liveTurn)
    func status() async throws {
        let dashboard = try await makeDashboard()
        let status = try await dashboard.voiceLiveStatus(profile: nil)
        #expect(status.mode == .chained)
    }

    @Test("speak-stream: start frame, even-length audio frames, then end", .liveTurn)
    func speakStream() async throws {
        let dashboard = try await makeDashboard()
        let task = try await openSocket(dashboard, .speak)
        defer { task.cancel(with: .goingAway, reason: nil) }
        try await task.send(.string(#"{"text":"Hello there. "}"#))
        try await task.send(.string(#"{"text":"This is a test."}"#))
        try await task.send(.string(#"{"done":true}"#))

        var sampleRate: Int?
        var audioFrames = 0
        var ended = false
        while !ended {
            switch try await receive(task, seconds: 30) {
            case .data(let data):
                #expect(data.count.isMultiple(of: 2))
                audioFrames += 1
            case .string(let text):
                let frame = try #require(json(text), "unparseable frame: \(text)")
                switch frame["type"] as? String {
                case "start": sampleRate = frame["sample_rate"] as? Int
                case "end": ended = true
                case let other: Issue.record("unexpected frame type \(other ?? "nil"): \(text)"); ended = true
                }
            @unknown default: Issue.record("unknown frame"); ended = true
            }
        }
        #expect((sampleRate ?? 0) > 0)
        #expect(audioFrames >= 1)
    }

    @Test("speak returns audio", .liveTurn)
    func speak() async throws {
        let dashboard = try await makeDashboard()
        let audio = try await dashboard.speak(text: "Hello", profile: nil)
        #expect(!audio.data.isEmpty)
        #expect(!audio.mimeType.isEmpty)
    }

    @Test("transcribe-stream answers an error or a final frame", .liveTurn)
    func transcribeStream() async throws {
        let dashboard = try await makeDashboard()
        let task = try await openSocket(dashboard, .transcribe)
        defer { task.cancel(with: .goingAway, reason: nil) }
        try await task.send(.string(#"{"sample_rate":16000}"#))
        // With no live STT the server answers right after accept; otherwise end the stream to get the final frame.
        try? await task.send(.string(#"{"eos":true}"#))
        let message = try await receive(task, seconds: 10)
        guard case .string(let text) = message else { Issue.record("binary frame from the transcribe socket"); return }
        let type = json(text)?["type"] as? String
        #expect(type == "error" || type == "final", "frame: \(text)")
    }

    @Test("uploading a silent WAV yields no text or reports STT unavailable", .liveTurn)
    func transcribeUpload() async throws {
        let dashboard = try await makeDashboard()
        do {
            let transcript = try await dashboard.transcribe(audio: Self.silentWAV(), mimeType: "audio/wav", profile: nil)
            #expect(transcript.isEmpty)
        } catch DashboardError.transcriptionUnavailable {
            // The throwaway server has no STT provider.
        }
    }

    @Test("stop phrases of a stock config are the built-in list", .liveTurn)
    func stopPhrases() async throws {
        let dashboard = try await makeDashboard()
        #expect(try await dashboard.voiceStopPhrases(profile: nil) == .builtIn)
    }

    @Test("prompt.submit accepts the voice origin", .liveTurn)
    func voicePrompt() async throws {
        let dashboard = try await makeDashboard()
        let client = GatewayClient(connectionURL: { try await dashboard.gatewayConnectionURL() })
        await client.start()
        do {
            try await submitVoiceTurn(client: client, dashboard: dashboard)
        } catch {
            await client.stop()
            throw error
        }
        await client.stop()
    }

    private func submitVoiceTurn(client: GatewayClient, dashboard: DashboardClient) async throws {
        var states = client.connectionStates().makeAsyncIterator()
        while let state = await states.next() {
            if state == .connected { break }
            if case .reconnecting = state { Issue.record("gateway failed to connect"); return }
        }
        let bots = try await client.listBots()
        let bot = try #require(bots.first { $0.isDefault } ?? bots.first)
        let session = try await client.createSession(profile: bot.name, title: "ios-voice-integration-test", hidden: true)
        do {
            let receipt = try await client.submit(
                runtimeID: session.runtimeID, text: "Reply with exactly: pong", origin: .voice(interrupted: false)
            )
            #expect([.streaming, .queued, .steered].contains(receipt.status))
            try? await client.interrupt(runtimeID: session.runtimeID)
        } catch {
            try? await dashboard.deleteSession(sessionID: session.storedID, profile: bot.name)
            throw error
        }
        try await dashboard.deleteSession(sessionID: session.storedID, profile: bot.name)
    }

    /// One second of 16 kHz mono 16-bit silence behind a 44-byte WAV header.
    private static func silentWAV() -> Data {
        let rate: UInt32 = 16_000
        let dataSize = UInt32(rate * 2)
        func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) } }
        func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
        var bytes = Array("RIFF".utf8) + le32(36 + dataSize) + Array("WAVE".utf8)
        bytes += Array("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(rate) + le32(rate * 2) + le16(2) + le16(16)
        bytes += Array("data".utf8) + le32(dataSize)
        return Data(bytes) + Data(count: Int(dataSize))
    }
}

private extension Trait where Self == ConditionTrait {
    static var liveTurn: Self { .enabled(if: LiveDashboardConfiguration.turn != nil, "set by `scripts/test.sh live`") }
}
