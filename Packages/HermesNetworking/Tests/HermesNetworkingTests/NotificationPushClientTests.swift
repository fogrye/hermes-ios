import Foundation
import HermesCore
import Testing

@testable import HermesNetworking

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func makeClient(transport: FakeHTTPTransport) -> DashboardClient {
    let credential = Credential.bearer(TokenSet(
        accessToken: "T", refreshToken: "RT", expiresAt: epoch.addingTimeInterval(3600), provider: "basic", userID: "tester"
    ))
    return DashboardClient(
        account: Account(server: testServer, credential: credential, displayName: "Tester"), store: nil, transport: transport,
        now: { epoch }, onSessionExpired: {}
    )
}

private let route = "/api/plugins/hermes-live-activity"

@Suite("DashboardClient – notification registration")
struct NotificationPushClientTests {
    @Test func aPluginThatSendsNotificationsIsDetected() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(#"{"plugin":"hermes-live-activity","version":"1.1.0","api":1,"ready":true,"problems":[],"notifications":true}"#)
        }
        #expect(try await makeClient(transport: transport).notificationAvailability() == .ready)
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET" && request.path == route + "/status" && request.header("Authorization") == "Bearer T")
    }

    @Test func anOlderPluginThatOnlyUpdatesActivitiesIsUnavailable() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ready":true,"problems":[],"push_to_start":true}"#) }
        #expect(try await makeClient(transport: transport).notificationAvailability() == .unavailable)
    }

    @Test func anInstalledButUnconfiguredPluginSaysWhatIsMissing() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(#"{"ready":false,"problems":["not configured: relay_secret"],"notifications":true}"#)
        }
        let client = makeClient(transport: transport)
        #expect(try await client.notificationAvailability() == .notReady(problems: ["not configured: relay_secret"]))
    }

    @Test(arguments: [403, 404, 405])
    func aServerWithoutThePluginIsNotAnError(status: Int) async throws {
        let transport = FakeHTTPTransport { _ in .json(status, #"{"detail":"Not Found"}"#) }
        #expect(try await makeClient(transport: transport).notificationAvailability() == .unavailable)
    }

    @Test func aWebPageWhereTheStatusBelongsIsNotThePlugin() async throws {
        let transport = FakeHTTPTransport { _ in .html("<html></html>") }
        #expect(try await makeClient(transport: transport).notificationAvailability() == .unavailable)
    }

    @Test func aServerErrorIsReportedNotHidden() async throws {
        let transport = FakeHTTPTransport { _ in .json(500, #"{"detail":"boom"}"#) }
        await #expect(throws: (any Error).self) { try await makeClient(transport: transport).notificationAvailability() }
    }

    @Test func registeringSendsTheDocumentedBody() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true}"#) }
        let registration = NotificationRegistration(
            token: "ab12", environment: .sandbox, bundleID: "xyz.kuvshynov.hermes", profiles: ["atlas", "scout"],
            prefs: .init(needsInput: true, finished: false, otherClient: true, schedule: false), server: "digest1"
        )
        try await makeClient(transport: transport).registerNotifications(deviceID: "D 1", registration)
        let request = try #require(transport.requests.first)
        #expect(request.method == "PUT" && request.path == route + "/devices/D%201/notifications")
        #expect(
            request.json == .object([
                "token": .string("ab12"), "environment": .string("sandbox"), "bundle_id": .string("xyz.kuvshynov.hermes"),
                "profiles": .array([.string("atlas"), .string("scout")]),
                "prefs": .object([
                    "needs_input": .bool(true), "finished": .bool(false), "other_client": .bool(true), "schedule": .bool(false),
                ]),
                "server": .string("digest1"),
                "scope": .string("own"),
            ])
        )
    }

    @Test func unregisteringAndPresenceUseTheirRoutes() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true}"#) }
        let client = makeClient(transport: transport)
        try await client.unregisterNotifications(deviceID: "D1")
        try await client.notificationPresence(deviceID: "D1", foreground: true, openSessions: ["S1"])
        let requests = transport.requests
        #expect(requests.map(\.method) == ["DELETE", "POST"])
        #expect(requests.map(\.path) == [route + "/devices/D1/notifications", route + "/presence"])
        #expect(
            requests[1].json
                == .object(["device_id": .string("D1"), "foreground": .bool(true), "open_sessions": .array([.string("S1")])])
        )
    }

    @Test func unregisteringWhatIsAlreadyGoneSucceeds() async throws {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"Not Found"}"#) }
        try await makeClient(transport: transport).unregisterNotifications(deviceID: "D1")
    }

    @Test func aRefusedRegistrationThrows() async throws {
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"this server sends Live Activity pushes for other.app"}"#) }
        let registration = NotificationRegistration(token: "ab12", environment: .production, bundleID: "x.y.z", server: "s")
        let client = makeClient(transport: transport)
        await #expect(throws: (any Error).self) { try await client.registerNotifications(deviceID: "D1", registration) }
    }

    @Test func reportingOwnChatsPostsTheirIdsToTheDevicesRoute() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"count":2}"#) }
        let accepted = try await makeClient(transport: transport)
            .reportOwnSessions(deviceID: "D 1", sessionIDs: ["s1", "s2"], sent: ["s2", "s2"])
        #expect(accepted)
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST" && request.path == route + "/devices/D%201/own-sessions")
        #expect(request.json == .object([
            "sessions": .array([.string("s1"), .string("s2")]), "sent": .array([.string("s2"), .string("s2")]),
        ]))
    }

    @Test(arguments: [403, 404, 405])
    func aPluginWithoutTheReportRouteIsNotAnError(status: Int) async throws {
        let transport = FakeHTTPTransport { _ in .json(status, #"{"detail":"Not Found"}"#) }
        let accepted = try await makeClient(transport: transport).reportOwnSessions(deviceID: "D1", sessionIDs: ["s1"], sent: [])
        #expect(accepted == false)
    }

    @Test func aFailedReportThrowsSoItIsTriedAgain() async throws {
        let transport = FakeHTTPTransport { _ in .json(500, #"{"detail":"boom"}"#) }
        await #expect(throws: (any Error).self) {
            _ = try await makeClient(transport: transport).reportOwnSessions(deviceID: "D1", sessionIDs: ["s1"], sent: [])
        }
    }
}
