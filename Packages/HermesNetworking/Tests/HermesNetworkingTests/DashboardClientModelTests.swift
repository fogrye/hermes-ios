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
}

@Suite("DashboardClient – agents (profiles)")
struct DashboardClientAgentTests {
    @Test func skillsAreFetchedForTheProfile() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"[{"name":"apple-notes","description":"Manage Apple Notes","category":"apple","locked":false,"enabled":true,"usage":0},"#
                    + #"{"name":"findmy","description":"Track devices","category":"apple","enabled":false}]"#
            )
        }
        let skills = try await makeClient(transport: transport).skills(profile: "scout")
        #expect(skills.map(\.name) == ["apple-notes", "findmy"])
        #expect(skills.map(\.enabled) == [true, false])
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET" && request.path == "/api/skills" && request.query == ["profile": "scout"])
    }

    @Test func theDefaultAgentsSkillsAreUnscoped() async throws {
        let transport = FakeHTTPTransport { _ in .json("[]") }
        _ = try await makeClient(transport: transport).skills(profile: nil)
        #expect(try #require(transport.requests.first).query.isEmpty)
    }

    @Test func theInstructionsAreReadFromTheSoulEndpoint() async throws {
        let transport = FakeHTTPTransport { _ in .json(##"{"content":"# Scout\nYou research.","exists":true}"##) }
        let soul = try await makeClient(transport: transport).soul(profile: "scout")
        #expect(soul == "# Scout\nYou research.")
        #expect(try #require(transport.requests.first).path == "/api/profiles/scout/soul")
    }

    @Test func anAgentWithoutInstructionsReadsAsEmpty() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"content":null,"exists":false}"#) }
        #expect(try await makeClient(transport: transport).soul(profile: "scout").isEmpty)
    }

    @Test func deletingAnAgentCallsTheProfileEndpoint() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"path":"/home/hermes/profiles/scout"}"#) }
        let result = try await makeClient(transport: transport).deleteProfile(name: "scout")
        #expect(result == ProfileDeletion(settlementPending: false))
        let request = try #require(transport.requests.first)
        #expect(request.method == "DELETE" && request.path == "/api/profiles/scout")
    }

    @Test func aDeletionThatIsStillSettlingIsReportedAsPending() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"ok":true,"path":"/p","identity_settled":false,"settlement_pending":true,"retry_command":"hermes profile delete scout"}"#
            )
        }
        let result = try await makeClient(transport: transport).deleteProfile(name: "scout")
        #expect(result.settlementPending)
    }

    @Test func deletingAnAlreadyDeletedAgentSucceeds() async throws {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"No profile named 'scout'."}"#) }
        #expect(try await makeClient(transport: transport).deleteProfile(name: "scout") == ProfileDeletion())
    }

    @Test func theDefaultProfileCannotBeDeleted() async throws {
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"Cannot delete the default profile (~/.hermes)."}"#) }
        await #expect(throws: DashboardError.http(status: 400, detail: "Cannot delete the default profile (~/.hermes).")) {
            try await makeClient(transport: transport).deleteProfile(name: "default")
        }
    }
}
