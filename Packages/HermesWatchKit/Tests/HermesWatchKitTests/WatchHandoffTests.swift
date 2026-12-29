import Foundation
import Testing

import HermesCore
@testable import HermesWatchKit

struct WatchHandoffTests {
    private static let account = Account(
        server: ServerAddress(baseURL: URL(string: "https://hermes.example.com")!),
        credential: .bearer(TokenSet(
            accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 2_000), provider: nil, userID: "u"
        )),
        displayName: "Yuri"
    )

    @Test func contextRoundTripsTheAccountAndTheAgentForNewChats() throws {
        let sent = WatchHandoff(account: Self.account, newChatProfile: "ops", sentAt: Date(timeIntervalSince1970: 1_000))
        let received = try #require(WatchHandoff.decode(context: try sent.context()))
        #expect(received == sent)
    }

    @Test func signedOutHandoffStaysADecodableHandoff() throws {
        let sent = WatchHandoff(account: nil, newChatProfile: nil)
        let received = try #require(WatchHandoff.decode(context: try sent.context()))
        #expect(received.account == nil)
    }

    @Test func contextWithoutAHandoffDecodesToNil() {
        #expect(WatchHandoff.decode(context: [:]) == nil)
        #expect(WatchHandoff.decode(context: ["other": Data()]) == nil)
    }

    @Test func malformedHandoffDecodesToNilInsteadOfSigningTheWatchOut() {
        #expect(WatchHandoff.decode(context: [WatchHandoff.contextKey: Data("{".utf8)]) == nil)
        #expect(WatchHandoff.decode(context: [WatchHandoff.contextKey: "not data"]) == nil)
    }

    @Test func accountDigestTracksTheAccountButNeverExposesIt() {
        var changed = Self.account
        changed.credential = .sessionToken("secret-token")
        let digest = WatchStorage.digest(of: Self.account)
        #expect(digest == WatchStorage.digest(of: Self.account))
        #expect(digest != WatchStorage.digest(of: changed))
        #expect(digest != WatchStorage.digest(of: nil))
        #expect(WatchStorage.digest(of: nil) == "none")
        #expect(!digest.contains("hermes.example.com"))
    }

    @Test func snapshotSurvivesEncodingWithItsChats() throws {
        let agent = WatchAgent(profile: "ops", title: "Ops", look: AgentLook(seed: "ops", name: "Ops"))
        let chat = WatchSnapshot.Chat(
            key: SessionKey(id: "s1", profile: "ops"), title: "Docker", profile: "ops",
            lastActive: Date(timeIntervalSince1970: 500), waitingForYou: true
        )
        let snapshot = WatchSnapshot(
            server: "https://hermes.example.com", agents: [agent], photoRevisions: ["ops": 3], chats: [chat],
            models: ["m1"], modelProviders: ["m1": "p"]
        )
        let decoded = try JSONDecoder().decode(WatchSnapshot.self, from: try JSONEncoder().encode(snapshot))
        #expect(decoded.agents == [agent])
        #expect(decoded.chats.first?.key == chat.key)
        #expect(decoded.chats.first?.waitingForYou == true)
        #expect(decoded.photoRevisions == ["ops": 3])
        #expect(decoded.modelProviders == ["m1": "p"])
    }
}
