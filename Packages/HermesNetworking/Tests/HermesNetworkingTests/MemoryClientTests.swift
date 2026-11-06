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

// Captured from a live 0.22.7 dashboard (isolated home, two agents).
private let graphJSON = #"""
{"nodes":[
 {"id":"memory:memory:0:dfde61f91164","label":"Scout watches the RSS feeds","kind":"memory","memorySource":"memory","timestamp":1794003201},
 {"id":"memory:profile:1:da0fccd79441","label":"Name: Yurii.","kind":"memory","memorySource":"profile","timestamp":1794003176}],
 "edges":[],"clusters":[{"category":"memory","count":2}],
 "memory":[
  {"source":"memory","timestamp":1794003201,"title":"Scout watches the RSS feeds",
   "body":"Scout watches the RSS feeds for Swift evolution proposals.","fingerprint":"dfde61f91164"},
  {"source":"profile","timestamp":1794003176,"title":"Name: Yurii.",
   "body":"Name: Yurii. Timezone: Europe/Prague.","fingerprint":"da0fccd79441"}],
 "stats":{"nodes":0}}
"""#

private let configJSON = #"""
{"model":"x","memory":{"memory_enabled":true,"user_profile_enabled":false,"write_approval":true,
 "memory_char_limit":2200,"user_char_limit":1375,"provider":""}}
"""#

private let statusJSON = #"""
{"active":"","providers":[{"name":"retaindb","description":"d","available":false,"configured":false,
 "status":"needs_config","setup":{"required_env":["RETAINDB_API_KEY"]}}],"builtin_files":{"memory":306,"user":99}}
"""#

private let providerFormJSON = #"""
{"name":"retaindb","label":"Retaindb","fields":[
 {"key":"api_key","label":"Api Key","kind":"secret","required":true,"value":"","is_set":false}]}
"""#

@Suite("DashboardClient – memory")
struct MemoryClientTests {
    @Test func entriesComeFromTheLearningGraphOfTheNamedAgent() async throws {
        let transport = FakeHTTPTransport { _ in .json(graphJSON) }
        let client = makeClient(transport: transport)
        let entries = try await client.memoryEntries(profile: "scout")
        _ = try await client.memoryEntries(profile: nil)
        #expect(transport.requests[0].method == "GET")
        #expect(transport.requests[0].path == "/api/learning/graph")
        #expect(transport.requests[0].query == ["profile": "scout"])
        #expect(transport.requests[1].query.isEmpty, "the default agent is the unscoped profile")
        #expect(entries.map(\.file) == [.memory, .user])
        #expect(entries[1].text == "Name: Yurii. Timezone: Europe/Prague.")
    }

    @Test func oneEntryIsReadByItsNodeID() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(#"{"ok":true,"kind":"memory","id":"memory:memory:0:dfde61f91164","label":"Scout","content":"Scout watches\nthe feeds"}"#)
        }
        let text = try await makeClient(transport: transport).memoryEntryText(id: "memory:memory:0:dfde61f91164", profile: "scout")
        let request = try #require(transport.requests.first)
        #expect(request.path == "/api/learning/node")
        #expect(request.query == ["id": "memory:memory:0:dfde61f91164", "profile": "scout"])
        #expect(text == "Scout watches\nthe feeds")
    }

    @Test func editPutsTheNewTextAndNamesTheAgent() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"message":"updated memory in MEMORY.md"}"#) }
        try await makeClient(transport: transport).updateMemoryEntry(
            id: "memory:memory:0:aa", text: "New\ntext", profile: "scout"
        )
        let request = try #require(transport.requests.first)
        #expect(request.method == "PUT")
        #expect(request.path == "/api/learning/node")
        #expect(request.query == ["profile": "scout"])
        #expect(request.json == .object(["id": .string("memory:memory:0:aa"), "content": .string("New\ntext")]))
    }

    @Test func deleteSendsTheIDInTheBody() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"message":"deleted memory from MEMORY.md"}"#) }
        try await makeClient(transport: transport).deleteMemoryEntry(id: "memory:profile:4:cc", profile: nil)
        let request = try #require(transport.requests.first)
        #expect(request.method == "DELETE")
        #expect(request.path == "/api/learning/node")
        #expect(request.query.isEmpty)
        #expect(request.json == .object(["id": .string("memory:profile:4:cc")]))
    }

    @Test func anEntryThatChangedIsStaleNotAGenericFailure() async throws {
        // 400 for edit and delete, 404 for the read: the same words from the server.
        for (status, call) in [(400, "edit"), (400, "delete"), (404, "read")] {
            let transport = FakeHTTPTransport { _ in .json(status, #"{"detail":"memory node id is stale — refresh the graph"}"#) }
            let client = makeClient(transport: transport)
            await #expect(throws: MemoryError.entryChanged, "\(call)") {
                switch call {
                case "edit": try await client.updateMemoryEntry(id: "x", text: "t", profile: nil)
                case "delete": try await client.deleteMemoryEntry(id: "x", profile: nil)
                default: _ = try await client.memoryEntryText(id: "x", profile: nil)
                }
            }
        }
    }

    @Test func aFileOrIndexThatIsGoneCountsAsChanged() async throws {
        for detail in ["memory index 9 out of range", "MEMORY.md not found"] {
            let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"\#(detail)"}"#) }
            await #expect(throws: MemoryError.entryChanged, "\(detail)") {
                _ = try await makeClient(transport: transport).memoryEntryText(id: "x", profile: nil)
            }
        }
    }

    @Test func aRefusedEditKeepsTheStoresReason() async throws {
        let detail = "Replacement would put memory at 3,066/2,200 chars. Shorten the new content."
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"\#(detail)"}"#) }
        await #expect(throws: MemoryError.rejected(detail)) {
            try await makeClient(transport: transport).updateMemoryEntry(id: "x", text: "long", profile: nil)
        }
    }

    @Test func otherFailuresStayDashboardErrors() async throws {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"Profile 'nosuch' does not exist."}"#) }
        await #expect(throws: DashboardError.notFound) {
            _ = try await makeClient(transport: transport).memoryEntries(profile: "nosuch")
        }
        let failing = FakeHTTPTransport { _ in .json(500, #"{"detail":"boom"}"#) }
        await #expect(throws: DashboardError.http(status: 500, detail: "boom")) {
            try await makeClient(transport: failing).deleteMemoryEntry(id: "x", profile: nil)
        }
    }

    @Test func settingsReadTheConfigsMemorySection() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(configJSON)
        }
        let settings = try await makeClient(transport: transport).memorySettings(profile: "scout")
        #expect(transport.requests[0].path == "/api/config")
        #expect(transport.requests[0].query == ["profile": "scout"])
        #expect(!settings.userProfileEnabled)
        #expect(settings.writeApproval)
    }

    @Test func switchingAFileSendsOnlyThatKeyOfTheMemorySection() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true}"#) }
        try await makeClient(transport: transport).setMemoryFile(.user, enabled: false, profile: "scout")
        let request = try #require(transport.requests.first)
        #expect(request.method == "PUT")
        #expect(request.path == "/api/config")
        #expect(request.query == ["profile": "scout"])
        #expect(request.json == .object(["config": .object(["memory": .object(["user_profile_enabled": .bool(false)])])]))
    }

    @Test func statusAndProviderSelection() async throws {
        let transport = FakeHTTPTransport { request in
            request.method == "GET"
                ? .json(statusJSON)
                : .json(#"{"ok":true,"active":""}"#)
        }
        let client = makeClient(transport: transport)
        let status = try await client.memoryStatus(profile: "scout")
        try await client.selectMemoryProvider("", profile: "scout")
        #expect(transport.requests[0].path == "/api/memory")
        #expect(status.providers.first?.readiness == .needsConfig)
        #expect(status.fileSizes[.memory] == 306)
        let select = transport.requests[1]
        #expect(select.method == "PUT")
        #expect(select.path == "/api/memory/provider")
        #expect(select.query == ["profile": "scout"])
        #expect(select.json == .object(["provider": .string("")]))
    }

    @Test func providerFormIsReadAndSavedThroughTheConfigRoute() async throws {
        let transport = FakeHTTPTransport { request in
            request.method == "GET"
                ? .json(providerFormJSON)
                : .json(#"{"ok":true,"active":"retaindb"}"#)
        }
        let client = makeClient(transport: transport)
        let config = try await client.memoryProviderConfig(name: "retaindb", profile: nil)
        try await client.saveMemoryProviderConfig(name: "retaindb", values: ["api_key": .string("k")], profile: nil)
        #expect(transport.requests[0].path == "/api/memory/providers/retaindb/config")
        #expect(config.fields.first?.kind == .secret)
        #expect(transport.requests[1].method == "PUT")
        #expect(transport.requests[1].path == "/api/memory/providers/retaindb/config")
        #expect(transport.requests[1].json == .object(["values": .object(["api_key": .string("k")])]))
    }

    @Test func resetNamesTheTargetAndReturnsWhatWasDeleted() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"deleted":["USER.md"]}"#) }
        let client = makeClient(transport: transport)
        let deleted = try await client.resetMemory(.user, profile: "scout")
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/memory/reset")
        #expect(request.query == ["profile": "scout"])
        #expect(request.json == .object(["target": .string("user")]))
        #expect(deleted == ["USER.md"])

        _ = try await client.resetMemory(.all, profile: nil)
        #expect(transport.requests[1].query == ["profile": "default"], "a backend with several agents refuses an unnamed reset")
    }
}
