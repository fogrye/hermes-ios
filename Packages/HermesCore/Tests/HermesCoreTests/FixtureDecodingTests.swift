import Foundation
import Testing
@testable import HermesCore

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func decode<T: Decodable>(_ type: T.Type, from name: String) throws -> T {
        try JSONDecoder().decode(type, from: data(name))
    }

    static func date(_ unix: Double) -> Date { Date(timeIntervalSince1970: unix) }
}

@Suite("Fixture decoding")
struct FixtureDecodingTests {
    @Test func statusDocument() throws {
        let status = try Fixture.decode(ServerStatus.self, from: "status")
        #expect(status.version == "0.22.7")
        #expect(status.authRequired)
        #expect(status.authProviders == ["basic"])
        #expect(status.authFlows == ["cookie", "native_pkce"])
        #expect(status.gatewayRunning == true)
    }

    @Test func statusWithoutAuthFieldsMeansNoSignIn() throws {
        let status = try JSONDecoder().decode(ServerStatus.self, from: Data(#"{"version":"1"}"#.utf8))
        #expect(!status.authRequired)
        #expect(status.authProviders.isEmpty)
        #expect(status.gatewayRunning == nil)
    }

    @Test func sessionsList() throws {
        struct Envelope: Decodable {
            var sessions: [SessionSummary]
            var total: Int
        }
        let page = try Fixture.decode(Envelope.self, from: "sessions-list")
        #expect(page.total == 3)
        #expect(page.sessions.count == 2)

        let pinned = page.sessions[0]
        #expect(pinned.id == "20261105_001437_866cfd")
        #expect(pinned.title == "List two fruits")
        #expect(pinned.preview?.hasPrefix("Think briefly") == true)
        #expect(pinned.pinned)
        #expect(!pinned.archived)
        #expect(!pinned.unread)
        #expect(!pinned.hidden)
        #expect(pinned.isActive)
        #expect(pinned.messageCount == 10)
        #expect(pinned.model == "nous/welcome")
        #expect(pinned.source == "gui")
        #expect(pinned.profile == nil, "the server's \"default\" profile is the unscoped profile")
        #expect(pinned.isDefaultProfile)
        #expect(pinned.startedAt == Fixture.date(1793834083.536841))
        #expect(pinned.lastActive == Fixture.date(1793834158.357971))

        let older = page.sessions[1]
        #expect(older.id.hasPrefix("local-59045068"))
        #expect(older.title == "Getting started")
        #expect(older.preview?.isEmpty == true)
        #expect(!older.pinned)
        #expect(!older.isActive)
        #expect(older.source == "local")
        #expect(older.messageCount == 4)
        #expect(older.lastActive == Fixture.date(1793270446.866871))
    }

    @Test func sessionRowTolerance() throws {
        let json = #"{"session_id":"abc","title":"","pinned":1,"hidden":1,"unread":0,"last_activity_at":100.5,"message_count":"x"}"#
        let row = try JSONDecoder().decode(SessionSummary.self, from: Data(json.utf8))
        #expect(row.id == "abc")
        #expect(row.title == nil)  // empty title means untitled
        #expect(row.pinned && row.hidden)  // 0/1 integers are accepted as booleans
        #expect(!row.unread)
        #expect(row.lastActive == Fixture.date(100.5))  // falls back to last_activity_at
        #expect(row.messageCount == 0)  // a malformed count does not fail the whole row
    }

    @Test("a search hit carries the matched message's snippet (the server's markers taken out) and who said it; a listed row has none")
    func searchHitSnippet() throws {
        // The shape `/api/sessions/search` answers with (0.23.x, captured from an isolated dashboard).
        let hit = #"""
        {"snippet":"Please review the  spreadsheet about the >>>zebrafish<<<\ngrant","role":"user","source":"gui","model":"mock-model",
         "session_id":"20261208_235153_771fe4","lineage_root":"20261208_235153_771fe4","profile":"default","is_default_profile":true,
         "id":"20261208_235153_771fe4","title":"Quarterly budget review","started_at":1796771064.4,"is_active":false,"message_count":2,
         "preview":"Please review the spreadsheet about the zebrafish grant","archived":false}
        """#
        let row = try JSONDecoder().decode(SessionSummary.self, from: Data(hit.utf8))
        #expect(row.id == "20261208_235153_771fe4")
        #expect(row.matchSnippet == "Please review the spreadsheet about the zebrafish grant")
        #expect(row.matchRole == "user")
        #expect(row.preview == "Please review the spreadsheet about the zebrafish grant")
        #expect(row.withoutSearchMatch.matchSnippet == nil && row.withoutSearchMatch.matchRole == nil)

        let listed = try JSONDecoder().decode(SessionSummary.self, from: Data(#"{"id":"a","title":"t"}"#.utf8))
        #expect(listed.matchSnippet == nil && listed.matchRole == nil)
        // A title-only hit has no message: the snippet is the preview or empty, never markers.
        let bare = try JSONDecoder().decode(SessionSummary.self, from: Data(#"{"id":"a","snippet":">>><<<","role":null}"#.utf8))
        #expect(bare.matchSnippet == nil)
        // What is stored for the next launch never carries it.
        let stored = try JSONDecoder().decode(SessionSummary.self, from: JSONEncoder().encode(row))
        #expect(stored.matchSnippet == nil && stored.matchRole == nil)
    }

    @Test("a branched chat names its parent; a /new reset, a plain parent link and an empty marker do not")
    func sessionRowForkParent() throws {
        func row(_ json: String) throws -> SessionSummary {
            try JSONDecoder().decode(SessionSummary.self, from: Data(json.utf8))
        }
        #expect(try row(#"{"id":"c","_branched_from":"p","parent_session_id":"p"}"#).forkParentID == "p")
        #expect(try row(#"{"id":"c","_branched_from":" p "}"#).forkParentID == "p")
        #expect(try row(#"{"id":"c","_branched_from":"p","_reset_from":"q"}"#).forkParentID == nil)
        // Compression continuations and resets keep `parent_session_id` without being forks.
        #expect(try row(#"{"id":"c","parent_session_id":"p"}"#).forkParentID == nil)
        #expect(try row(#"{"id":"c","_branched_from":"","parent_session_id":"p"}"#).forkParentID == nil)
        #expect(try row(#"{"id":"c","_branched_from":null}"#).forkParentID == nil)
        #expect(try row(#"{"id":"c","_branched_from":7}"#).forkParentID == nil)
    }

    @Test func mutationSnapshot() throws {
        let json = #"{"session_id":"s","exists":true,"runtime_revision":7,"runtime_generation":3}"#
        let snapshot = try JSONDecoder().decode(MutationSnapshot.self, from: Data(json.utf8))
        #expect(snapshot == MutationSnapshot(exists: true, runtimeRevision: 7, runtimeGeneration: 3))
    }

    @Test func sessionMessages() throws {
        struct Envelope: Decodable { var messages: [RawMessage] }
        let rows = try Fixture.decode(Envelope.self, from: "session-messages").messages
        #expect(rows.map(\.rowID) == Array(5...14))
        #expect(rows.map(\.role) == [.user, .assistant, .user, .assistant, .tool, .assistant, .user, .assistant, .tool, .assistant])

        let first = rows[0]
        #expect(first.content.hasPrefix("Think briefly"))
        #expect(first.toolCalls.isEmpty)
        #expect(first.reasoning == nil)
        #expect(first.timestamp == Fixture.date(1793834083.538356))

        #expect(rows[1].content == "- Apple\n- Mango\n\n`fruit`")
        #expect(rows[1].finishReason == "stop")

        // Assistant row announcing a tool call: empty content, reasoning, arguments kept as the raw JSON text.
        let toolCaller = rows[3]
        #expect(toolCaller.content.isEmpty)
        #expect(toolCaller.finishReason == "tool_calls")
        #expect(toolCaller.reasoning?.hasPrefix("**Figuring out tool usage**") == true)
        #expect(toolCaller.toolCalls == [
            RawToolCall(id: "call_yvw7z4vMzTGFhB0WNgdpvrzu", name: "terminal", arguments: #"{"command":"echo hermes-ios-probe"}"#)
        ])

        // Tool row: result is a JSON string, linked to the call by id.
        let toolRow = rows[4]
        #expect(toolRow.role == .tool)
        #expect(toolRow.toolCallID == "call_yvw7z4vMzTGFhB0WNgdpvrzu")
        #expect(toolRow.toolName == "terminal")
        let result = try #require(JSONValue.parse(toolRow.content))
        #expect(result["output"]?.stringValue == "hermes-ios-probe")
        #expect(result["exit_code"]?.intValue == 0)
        #expect(result["error"]?.isNull == true)

        // User row with attachments keeps the stored markers verbatim (parsed later by the chat layer).
        #expect(rows[6].content.contains("@file:/Users/yuriikuvshynov/.hermes/attachments/note.txt"))
        #expect(rows[6].content.contains("--- Attached Context ---"))
        #expect(rows[6].content.hasSuffix("@image:/Users/yuriikuvshynov/.hermes/images/upload_lbyaywpa.png"))

        let vision = rows[7]
        #expect(vision.toolCalls.first?.name == "vision_analyze")
        let visionCall = try #require(vision.toolCalls.first)
        let visionArgs = try #require(JSONValue.parse(visionCall.arguments))
        #expect(visionArgs["question"]?.stringValue == "Describe the image in exactly 5 words.")
        #expect(rows[8].toolName == "vision_analyze")
        #expect(rows[9].reasoning?.hasPrefix("**Preparing quote attachment**") == true)
    }

    @Test func rawMessageToleratesNonStringContentAndArguments() throws {
        let json = """
        {"id": 1, "role": "assistant", "content": null, "reasoning": "",
         "tool_calls": [{"id": "c1", "function": {"name": "t", "arguments": {"b": 1, "a": [true]}}},
                        {"function": {"name": "no-id"}}]}
        """
        let row = try JSONDecoder().decode(RawMessage.self, from: Data(json.utf8))
        #expect(row.content.isEmpty)
        #expect(row.reasoning == nil)
        #expect(row.toolCalls.count == 1)  // a call without an id cannot be matched to a result and is dropped
        #expect(JSONValue.parse(row.toolCalls[0].arguments) == .object(["a": .array([.bool(true)]), "b": .number(1)]))

        let unknownRole = try JSONDecoder().decode(RawMessage.self, from: Data(#"{"role":"developer","content":"x"}"#.utf8))
        #expect(unknownRole.role == .system)
    }

    @Test func rawMessageReadsTheStoppedMarkOfAnInterruptedTurn() throws {
        func row(_ json: String) throws -> RawMessage {
            try JSONDecoder().decode(RawMessage.self, from: Data(json.utf8))
        }
        // What the dashboard serves: the metadata as an object.
        #expect(try row(#"{"id":2,"role":"assistant","content":"Once","display_metadata":{"interrupted":true}}"#).interrupted)
        // A row read as stored: the metadata as JSON text (Desktop reads both).
        #expect(try row(#"{"id":2,"role":"assistant","content":"Once","display_metadata":"{\"interrupted\": true}"}"#).interrupted)
        // Anything else is not a stop.
        #expect(try !row(#"{"id":2,"role":"assistant","content":"Once","display_metadata":{"interrupted":false}}"#).interrupted)
        #expect(try !row(#"{"id":2,"role":"assistant","content":"Once","display_metadata":{"reactions":[]}}"#).interrupted)
        #expect(try !row(#"{"id":2,"role":"assistant","content":"Once","display_metadata":"not json"}"#).interrupted)
        #expect(try !row(#"{"id":2,"role":"assistant","content":"Once","display_metadata":null}"#).interrupted)
        #expect(try !row(#"{"id":2,"role":"assistant","content":"Once"}"#).interrupted)
    }

    @Test func profilesListBecomesBots() throws {
        struct Envelope: Decodable { var profiles: [BotProfile] }
        let bots = try Fixture.decode(Envelope.self, from: "profiles-list").profiles
        let bot = try #require(bots.first)
        #expect(bots.count == 1)
        #expect(bot.name == "default")
        #expect(bot.id == "default")
        #expect(bot.displayName == nil)  // empty display_name
        #expect(bot.title == "Hermes")  // default profile is shown as Hermes
        #expect(bot.description == nil)
        #expect(bot.model == "anthropic/claude-opus-4.6")
        #expect(bot.provider == "auto")
        #expect(bot.isDefault)
        #expect(!bot.hasAvatar)
        #expect(!bot.isWorking)
        #expect(bot.meta == nil)
        #expect(bot.lastSession?.id == "20261105_001437_866cfd")
        #expect(bot.lastSession?.title == "List two fruits")
        #expect(bot.lastSession?.messageCount == 10)
        #expect(bot.canonicalSession?.id == "local-51afe146f0ccc2a8e06bc435942b9e622c3570136cdeb63295a3d2d6afcb952e")
        #expect(bot.canonicalSession?.title == "Bot Chat")
        #expect(bot.canonicalSession?.messageCount == 0)
        #expect(bot.lastActive == Fixture.date(1793834158.357971))
    }

    @Test func botPresentationMetaAndWorkerState() throws {
        let json = """
        {"name":"coder","display_name":"Coder","worker_session":{"id":"w"},
         "ui_meta":{"hermes-bots":{"color":"#ff0","imageKind":"photo","title":"Pair","pinned":1}}}
        """
        let bot = try JSONDecoder().decode(BotProfile.self, from: Data(json.utf8))
        #expect(bot.isWorking)
        #expect(bot.title == "Pair")  // ui_meta title wins over display_name
        #expect(bot.meta?.color == "#ff0")
        #expect(bot.meta?.imageKind == "photo")
        #expect(bot.meta?.pinned == true)
        #expect(bot.meta?.hidden == false)
    }

    @Test func providerListDefaults() throws {
        let json = #"{"providers":[{"name":"basic","display_name":"Username & Password","supports_password":true},{"name":"nous"}]}"#
        struct Envelope: Decodable { var providers: [AuthProviderInfo] }
        let providers = try JSONDecoder().decode(Envelope.self, from: Data(json.utf8)).providers
        #expect(providers[0].supportsPassword && providers[0].displayName == "Username & Password")
        #expect(providers[1] == AuthProviderInfo(name: "nous", displayName: "nous", supportsPassword: false))
        let discovery = AuthDiscovery(
            server: ServerAddress(baseURL: URL(string: "https://h")!),
            status: ServerStatus(version: nil, authRequired: true, authProviders: [], authFlows: [], gatewayRunning: nil),
            providers: providers
        )
        #expect(discovery.passwordProviders.map(\.name) == ["basic"])
        #expect(discovery.browserProviders.map(\.name) == ["nous"])
        #expect(discovery.requiresSignIn)
    }
}
