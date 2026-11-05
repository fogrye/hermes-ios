import Foundation
import HermesCore
import Testing

@testable import HermesNetworking

private func makeClient(transport: FakeHTTPTransport) -> DashboardClient {
    DashboardClient(
        account: Account(server: testServer, credential: .sessionToken("tok"), displayName: "Tester"), store: nil,
        transport: transport, onSessionExpired: {}
    )
}

@Suite("DashboardClient – model selection")
struct DashboardClientModelTests {
    @Test func modelOptionsAreFetchedForTheProfileAndDecoded() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"providers":[{"slug":"nous","name":"Nous · free tier","models":["nous/welcome"],"total_models":1,"#
                    + #""authenticated":true,"is_current":false,"capabilities":{"nous/welcome":{"fast":false,"reasoning":true,"#
                    + #""can_disable_reasoning":true}},"featured_models":[]}],"model":"anthropic/claude-opus-4.6","provider":"auto"}"#
            )
        }
        let options = try await makeClient(transport: transport).modelOptions(profile: "work")
        #expect(options.providers.map(\.slug) == ["nous"])
        #expect(options.capabilities(provider: "nous", model: "nous/welcome")?.canDisableReasoning == true)
        #expect(options.model == "anthropic/claude-opus-4.6")
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/model/options")
        #expect(request.query == ["profile": "work"])
    }

    @Test func settingTheDefaultPostsTheMainScopeAssignment() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"provider":"anthropic","model":"claude-opus-5"}"#) }
        let result = try await makeClient(transport: transport).setDefaultModel(
            provider: "anthropic", model: "claude-opus-5", profile: nil, confirmExpensive: false
        )
        #expect(result == .applied(model: "claude-opus-5", deferred: false))
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/model/set")
        #expect(request.query.isEmpty)
        #expect(request.json == .object([
            "scope": .string("main"), "provider": .string("anthropic"), "model": .string("claude-opus-5"),
        ]))
    }

    @Test func aGuardedModelAsksForConfirmationAndTheResendCarriesTheFlag() async throws {
        let transport = FakeHTTPTransport { request in
            request.json?["confirm_expensive_model"]?.boolValue == true
                ? .json(#"{"ok":true,"provider":"anthropic","model":"claude-opus-5"}"#)
                : .json(
                    #"{"ok":false,"scope":"main","provider":"anthropic","model":"claude-opus-5","#
                        + #""confirm_required":true,"confirm_message":"Opus is expensive."}"#
                )
        }
        let client = makeClient(transport: transport)
        let first = try await client.setDefaultModel(
            provider: "anthropic", model: "claude-opus-5", profile: "work", confirmExpensive: false
        )
        #expect(first == .confirmationRequired(message: "Opus is expensive."))
        #expect(transport.requests[0].json?["confirm_expensive_model"] == nil)

        let second = try await client.setDefaultModel(
            provider: "anthropic", model: "claude-opus-5", profile: "work", confirmExpensive: true
        )
        #expect(second == .applied(model: "claude-opus-5", deferred: false))
        #expect(transport.requests[1].json?["confirm_expensive_model"] == .bool(true))
        #expect(transport.requests[1].query == ["profile": "work"])
    }

    @Test func aRejectedAssignmentSurfacesTheServerDetail() async throws {
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"scope must be 'main' or 'auxiliary'"}"#) }
        await #expect(throws: DashboardError.http(status: 400, detail: "scope must be 'main' or 'auxiliary'")) {
            try await makeClient(transport: transport).setDefaultModel(
                provider: "p", model: "m", profile: nil, confirmExpensive: false
            )
        }
    }
}
