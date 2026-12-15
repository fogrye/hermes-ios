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

@Suite("DashboardClient – Live Activity push registration")
struct LiveActivityPushClientTests {
    @Test func aReadyPluginIsDetected() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"plugin":"hermes-live-activity","version":"1.0.0","api":1,"ready":true,"problems":[],"#
                    + #""push_to_start":true,"bundle_id":"xyz.kuvshynov.hermes"}"#
            )
        }
        let availability = try await makeClient(transport: transport).liveActivityPushAvailability()
        #expect(availability == .ready(pushToStart: true))
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET" && request.path == route + "/status")
        #expect(request.header("Authorization") == "Bearer T")
    }

    @Test func anInstalledButUnconfiguredPluginSaysWhatIsMissing() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(#"{"ready":false,"problems":["not configured: key_id, team_id"],"push_to_start":true}"#)
        }
        let availability = try await makeClient(transport: transport).liveActivityPushAvailability()
        #expect(availability == .notReady(problems: ["not configured: key_id, team_id"]))
        #expect(!availability.isReady)
    }

    @Test func aServerWithoutThePluginIsNotAnError() async throws {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"Not Found"}"#) }
        #expect(try await makeClient(transport: transport).liveActivityPushAvailability() == .unavailable)
    }

    @Test func aPluginThatIsNotEnabledForTheProfileIsUnavailableToo() async throws {
        let transport = FakeHTTPTransport { _ in .json(403, #"{"detail":"plugin disabled"}"#) }
        #expect(try await makeClient(transport: transport).liveActivityPushAvailability() == .unavailable)
    }

    @Test func aWebPageWhereTheStatusBelongsIsNotThePlugin() async throws {
        let transport = FakeHTTPTransport { _ in .json(200, "<html>SPA</html>") }
        #expect(try await makeClient(transport: transport).liveActivityPushAvailability() == .unavailable)
    }

    @Test func aServerErrorIsReportedNotHidden() async throws {
        let transport = FakeHTTPTransport { _ in .json(500, #"{"detail":"boom"}"#) }
        await #expect(throws: DashboardError.self) { try await makeClient(transport: transport).liveActivityPushAvailability() }
    }

    @Test func registeringSendsTheDocumentedBody() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true}"#) }
        let registration = LiveActivityRegistration(
            activityID: "A1", deviceID: "D1", sessionID: "20261120_101010_abcdef", profile: "atlas", pushToken: "abcd1234",
            environment: .sandbox, bundleID: "xyz.kuvshynov.hermes", showTools: false,
            base: .init(
                chatTitle: "Fix the build", agentName: "Atlas", avatarFile: "atlas.png",
                chatID: "20261120_101010_abcdef", profile: "atlas"
            )
        )
        try await makeClient(transport: transport).registerLiveActivity(registration)
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST" && request.path == route + "/activities")
        #expect(request.json == .object([
            "activity_id": .string("A1"), "device_id": .string("D1"), "session_id": .string("20261120_101010_abcdef"),
            "profile": .string("atlas"), "push_token": .string("abcd1234"), "environment": .string("sandbox"),
            "bundle_id": .string("xyz.kuvshynov.hermes"), "show_tools": .bool(false),
            "base": .object([
                "chatTitle": .string("Fix the build"), "agentName": .string("Atlas"), "avatarFile": .string("atlas.png"),
                "chatID": .string("20261120_101010_abcdef"), "profile": .string("atlas"),
            ]),
        ]))
        #expect(request.header("Content-Type") == "application/json")
    }

    @Test func unregisteringAnActivityThatIsAlreadyGoneSucceeds() async throws {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"Not Found"}"#) }
        let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        try await makeClient(transport: transport).unregisterLiveActivity(id: id)
        let request = try #require(transport.requests.first)
        #expect(request.method == "DELETE")
        #expect(request.path == route + "/activities/" + id)
    }

    @Test func aRefusedRegistrationThrows() async throws {
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"this server sends Live Activity pushes for other.app"}"#) }
        let registration = LiveActivityRegistration(
            activityID: "A1", deviceID: "D1", sessionID: "s", profile: "", pushToken: "ab", environment: .production,
            bundleID: "xyz.kuvshynov.hermes", showTools: true, base: .init(chatTitle: "t", agentName: "a")
        )
        await #expect(throws: DashboardError.self) { try await makeClient(transport: transport).registerLiveActivity(registration) }
    }

    @Test func pushToStartAndPresenceUseTheirRoutes() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true}"#) }
        let client = makeClient(transport: transport)
        try await client.registerPushToStart(deviceID: "D1", token: "ff00", environment: .production, bundleID: "xyz.kuvshynov.hermes")
        try await client.unregisterPushToStart(deviceID: "D1")
        try await client.liveActivityPresence(deviceID: "D1", foreground: true, activityIDs: ["A1", "A2"])
        let requests = transport.requests
        #expect(requests.map(\.method) == ["PUT", "DELETE", "POST"])
        #expect(
            requests.map(\.path) == [route + "/devices/D1/push-to-start", route + "/devices/D1/push-to-start", route + "/presence"]
        )
        #expect(
            requests[0].json
                == .object([
                    "token": .string("ff00"), "environment": .string("production"), "bundle_id": .string("xyz.kuvshynov.hermes"),
                    "scope": .string("own"),
                ])
        )
        #expect(
            requests[2].json
                == .object(["device_id": .string("D1"), "foreground": .bool(true), "activity_ids": .array([.string("A1"), .string("A2")])])
        )
    }
}
