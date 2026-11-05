import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// Agent (profile) calls: `profiles.describe` / `configure` / `create` / `set_asset` and the per-profile reasoning default.
@Suite("GatewayClient – agents", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientAgentTests {
    typealias Harness = GatewayClientTests.Harness

    private func nextFrame(_ socket: FakeWebSocket, method: String, number: Int = 1) async throws -> (id: Int, params: JSONValue) {
        try await eventually("\(method) #\(number)") {
            socket.sentObjects.filter { $0["method"]?.stringValue == method }.count >= number
        }
        let frame = try #require(socket.sentObjects.filter { $0["method"]?.stringValue == method }[number - 1])
        return (try #require(frame["id"]?.intValue), frame["params"] ?? .null)
    }

    private func reply(_ socket: FakeWebSocket, id: Int, result: String) {
        socket.push(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#)
    }

    @Test("describe asks for one profile and decodes instructions, model, skills and toolsets")
    func describe() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let description = h.client.describeProfile(name: "scout")
        let sent = try await nextFrame(socket, method: "profiles.describe")
        #expect(sent.params == .object(["name": .string("scout")]))
        reply(
            socket, id: sent.id,
            result: ##"{"name":"scout","description":"Research helper","soul":"# Scout","##
                + ##""model":{"provider":"anthropic","default":"claude-sonnet-5"},"##
                + #""skills":[{"name":"a","enabled":true},{"name":"b","enabled":false}],"#
                + #""toolsets":[{"name":"web","label":"Web","description":"search","tool_count":2,"enabled":true}],"#
                + #""toolsets_pinned":false,"mcp_servers":[]}"#
        )
        let result = try await description
        #expect(result.soul == "# Scout")
        #expect(result.model == "claude-sonnet-5" && result.modelProvider == "anthropic")
        #expect(result.disabledSkills == ["b"])
        #expect(result.toolsets.map(\.name) == ["web"])
        await h.client.stop()
    }

    @Test("configure sends only the requested sections and reads each `applied` flag")
    func configureSections() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.configureProfile(
            name: "scout",
            changes: ProfileChanges(
                soul: "# New", description: "Desc", disabledSkills: ["b"], enabledToolsets: ["web", "file"],
                uiMeta: ["hermes-bots": .object(["title": .string("Scout")])], uiMetaExpectedRevisions: ["hermes-bots": 3]
            )
        )
        let sent = try await nextFrame(socket, method: "profiles.configure")
        #expect(sent.params == .object([
            "name": .string("scout"), "soul": .string("# New"), "description": .string("Desc"),
            "disabled_skills": .array([.string("b")]), "enabled_toolsets": .array([.string("web"), .string("file")]),
            "ui_meta": .object(["hermes-bots": .object(["title": .string("Scout")])]),
            "ui_meta_expected_revisions": .object(["hermes-bots": .number(3)]),
        ]))
        reply(
            socket, id: sent.id,
            result: #"{"ok":false,"applied":{"soul":true,"description":true,"skills":true,"toolsets":false,"ui_meta":true,"#
                + #""ui_meta_revisions":{"hermes-bots":4}}}"#
        )
        let applied = try await result
        #expect(!applied.ok)
        #expect(applied.applied.toolsets == false && applied.applied.skills == true)
        #expect(applied.applied.uiMetaRevisions == ["hermes-bots": 4])
        await h.client.stop()
    }

    @Test("a model change sends model and provider, and the confirmation flag only when asked")
    func configureModel() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let selection = ModelSelection(provider: "anthropic", model: "claude-opus-5")
        async let first = h.client.configureProfile(name: "scout", changes: ProfileChanges(model: selection))
        let one = try await nextFrame(socket, method: "profiles.configure")
        #expect(one.params == .object(["name": .string("scout"), "model": .string("claude-opus-5"), "provider": .string("anthropic")]))
        reply(socket, id: one.id, result: #"{"ok":true,"applied":{},"confirm_required":true,"confirm_message":"Expensive."}"#)
        #expect(try await first.confirmMessage == "Expensive.")

        async let second = h.client.configureProfile(name: "scout", changes: ProfileChanges(model: selection, confirmExpensiveModel: true))
        let two = try await nextFrame(socket, method: "profiles.configure", number: 2)
        #expect(two.params["confirm_expensive_model"] == .bool(true))
        reply(socket, id: two.id, result: #"{"ok":true,"applied":{"model":true}}"#)
        #expect(try await second.applied.model == true)
        await h.client.stop()
    }

    @Test("create carries every option and returns what the server wrote")
    func create() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let created = h.client.createProfile(NewProfile(
            name: "scout", description: "Research helper", cloneFrom: "default", noSkills: true, soul: "# Scout",
            model: ModelSelection(provider: "anthropic", model: "claude-sonnet-5"), mirrorCredentials: false
        ))
        let sent = try await nextFrame(socket, method: "profiles.create")
        #expect(sent.params == .object([
            "name": .string("scout"), "description": .string("Research helper"), "no_skills": .bool(true),
            "mirror_credentials": .bool(false), "clone_from": .string("default"), "soul": .string("# Scout"),
            "model": .string("claude-sonnet-5"), "provider": .string("anthropic"),
        ]))
        reply(
            socket, id: sent.id,
            result: #"{"ok":true,"name":"scout","path":"/p","soul_written":true,"model_set":true,"mirrored":{"env":false}}"#
        )
        #expect(try await created == ProfileCreation(name: "scout", soulWritten: true, modelSet: true))
        await h.client.stop()
    }

    @Test("a fresh agent sends no clone source, soul or model")
    func createFresh() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let created = h.client.createProfile(NewProfile(name: "plain"))
        let sent = try await nextFrame(socket, method: "profiles.create")
        #expect(sent.params == .object([
            "name": .string("plain"), "description": .string(""), "no_skills": .bool(false), "mirror_credentials": .bool(true),
        ]))
        reply(socket, id: sent.id, result: #"{"ok":true,"name":"plain","path":"/p","soul_written":false,"model_set":false}"#)
        #expect(try await created == ProfileCreation(name: "plain"))
        await h.client.stop()
    }

    @Test("a name the server refuses surfaces its message")
    func createRefused() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let task = Task { [client = h.client] in try await client.createProfile(NewProfile(name: "root")) }
        let sent = try await nextFrame(socket, method: "profiles.create")
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"error":{"code":4062,"message":"Profile name 'root' is reserved."}}"#)
        await #expect(throws: GatewayError.rpc(code: 4062, message: "Profile name 'root' is reserved.")) { try await task.value }
        await h.client.stop()
    }

    @Test("the avatar is a data URL asset; clearing sends clear")
    func avatar() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let set: Void = h.client.setProfileAvatar(name: "scout", imageData: Data([1, 2, 3]), mimeType: "image/jpeg")
        let one = try await nextFrame(socket, method: "profiles.set_asset")
        #expect(one.params == .object([
            "name": .string("scout"), "asset": .string("avatar"), "data": .string("data:image/jpeg;base64,AQID"),
        ]))
        reply(socket, id: one.id, result: #"{"ok":true,"asset":"avatar","size":3}"#)
        try await set

        async let clear: Void = h.client.clearProfileAvatar(name: "scout")
        let two = try await nextFrame(socket, method: "profiles.set_asset", number: 2)
        #expect(two.params == .object(["name": .string("scout"), "asset": .string("avatar"), "clear": .bool(true)]))
        reply(socket, id: two.id, result: #"{"ok":true,"asset":"avatar","size":0,"removed":1}"#)
        try await clear
        await h.client.stop()
    }

    @Test("the reasoning default is read and written for the profile, globally")
    func reasoningDefault() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let level = h.client.profileReasoning(name: "scout")
        let get = try await nextFrame(socket, method: "config.get")
        #expect(get.params == .object(["key": .string("reasoning"), "profile": .string("scout")]))
        reply(socket, id: get.id, result: #"{"value":"high","display":"show"}"#)
        #expect(try await level == .high)

        async let set: Void = h.client.setProfileReasoning(name: "scout", effort: .none)
        let put = try await nextFrame(socket, method: "config.set")
        #expect(put.params == .object([
            "key": .string("reasoning"), "value": .string("none"), "scope": .string("global"), "profile": .string("scout"),
        ]))
        reply(socket, id: put.id, result: #"{"key":"reasoning","value":"none"}"#)
        try await set
        await h.client.stop()
    }
}
