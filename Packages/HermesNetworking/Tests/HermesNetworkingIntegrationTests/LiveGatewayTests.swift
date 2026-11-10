import Foundation
import HermesChat
import HermesCore
import HermesGateway
import Testing

@testable import HermesNetworking

/// Signs in with the app's `AuthService`, connects the app's `GatewayClient` through `DashboardClient`'s ticket URL,
/// streams one tiny model turn into the transcript reducer and deletes the session it created.
/// Writes to the dashboard, so it needs `HERMES_LIVE_TURN=1` (see `LiveDashboardConfiguration.turn`).
@Suite("Live gateway", .serialized, .timeLimit(.minutes(3)))
struct LiveGatewayTests {
    @Test(
        "sign in, connect, list bots, create a hidden session, stream a turn into the reducer, delete the session",
        .enabled(if: LiveDashboardConfiguration.turn != nil, "set by `scripts/test.sh live` with HERMES_UITEST_MUTATE_URL")
    )
    func liveTurn() async throws {
        let configuration = try #require(LiveDashboardConfiguration.turn)
        let server = try ServerAddress.parse(configuration.baseURL)
        let account = try await AuthService().signInWithPassword(
            server: server, provider: "basic", username: configuration.username, password: configuration.password
        )
        let dashboard = DashboardClient(account: account, store: InMemoryAccountStore(), onSessionExpired: {})

        let client = GatewayClient(connectionURL: { try await dashboard.gatewayConnectionURL() })
        let events = client.events()
        await client.start()
        // The socket is closed before the test ends, whatever happened in between (a task started from a `defer` may
        // never run before the process exits).
        do {
            try await exercise(client: client, events: events, dashboard: dashboard)
        } catch {
            await client.stop()
            throw error
        }
        await client.stop()
    }

    private func exercise(client: GatewayClient, events: AsyncStream<GatewayEvent>, dashboard: DashboardClient) async throws {
        var states = client.connectionStates().makeAsyncIterator()
        while let state = await states.next() {
            if state == .connected { break }
            if case .reconnecting = state { Issue.record("gateway failed to connect"); return }
        }

        let bots = try await client.listBots()
        #expect(!bots.isEmpty)
        let bot = bots.first { $0.isDefault } ?? bots[0]

        let session = try await client.createSession(profile: bot.name, title: "ios-integration-test", hidden: true)
        do {
            try await runTurn(client: client, events: events, session: session)
        } catch {
            try? await dashboard.deleteSession(sessionID: session.storedID, profile: bot.name)
            throw error
        }
        try await dashboard.deleteSession(sessionID: session.storedID, profile: bot.name)
    }

    private func runTurn(client: GatewayClient, events: AsyncStream<GatewayEvent>, session: LiveSession) async throws {
        #expect(!session.runtimeID.isEmpty)
        #expect(!session.storedID.isEmpty)

        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "Reply with exactly: pong", attachments: [], at: Date())
        let receipt = try await client.submit(runtimeID: session.runtimeID, text: "Reply with exactly: pong")
        transcript.updateDelivery(of: "local-1", to: .sent)
        transcript.setRunning(true, at: Date())
        #expect([.streaming, .queued, .steered].contains(receipt.status))

        let seed = transcript
        let final = try await withThrowingTaskGroup(of: ChatTranscript?.self) { group in
            group.addTask {
                var local = seed
                for await event in events where event.sessionID == session.runtimeID {
                    local.apply(event, at: Date())
                    if case .messageComplete = event.kind { return local }
                    if case .error = event.kind { return local }
                }
                return local
            }
            group.addTask {
                try await Task.sleep(for: .seconds(120))
                throw GatewayError.timeout(method: "live turn")
            }
            let first = try await group.next()
            group.cancelAll()
            return first.flatMap { $0 }
        }
        transcript = try #require(final)

        #expect(!transcript.isRunning)
        let assistantTexts = transcript.items.compactMap { item -> String? in
            if case let .assistant(message) = item { return message.text }
            return nil
        }
        let last = try #require(assistantTexts.last)
        #expect(last.lowercased().contains("pong"), "assistant said: \(last)")
        #expect(transcript.items.allSatisfy { item in
            if case let .assistant(message) = item { return !message.isStreaming }
            return true
        })
    }
}
