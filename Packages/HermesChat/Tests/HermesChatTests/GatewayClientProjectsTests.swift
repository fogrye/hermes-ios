import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// `projects.*`, `session.workspace.move` and the working folder of `session.create`.
@Suite("GatewayClient – projects", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientProjectsTests {
    typealias Harness = GatewayClientTests.Harness

    private func nextFrame(_ socket: FakeWebSocket, method: String) async throws -> (id: Int, params: JSONValue) {
        try await eventually(method) { socket.sentObjects.contains { $0["method"]?.stringValue == method } }
        let frame = try #require(socket.sentObjects.first { $0["method"]?.stringValue == method })
        return (try #require(frame["id"]?.intValue), frame["params"] ?? .null)
    }

    private func reply(_ socket: FakeWebSocket, id: Int, result: String) {
        socket.push(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#)
    }

    /// One line: the socket frames messages by newline.
    private let atlas = #"{"id":"p_1","slug":"atlas","name":"Atlas","description":"Mapping","icon":"rocket","#
        + #""color":"hsl(210 68% 58%)","board_slug":null,"primary_path":"/r/atlas","archived":false,"created_at":1794075909,"#
        + #""folders":[{"path":"/r/atlas","label":null,"is_primary":true,"added_at":1794075909}]}"#

    @Test("a new chat in a project goes out with its folder and cwd_explicit")
    func createWithFolder() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let session = h.client.createSession(
            profile: "research", title: nil, hidden: false, overrides: SessionOverrides(cwd: "/r/atlas-wt")
        )
        let sent = try await nextFrame(socket, method: "session.create")
        #expect(sent.params == .object([
            "source": .string("gui"), "profile": .string("research"), "cwd": .string("/r/atlas-wt"), "cwd_explicit": .bool(true),
        ]))
        reply(
            socket, id: sent.id,
            result: #"{"session_id":"rt","stored_session_id":"st","#
                + #""info":{"cwd":"/r/atlas-wt","branch":"login-flow","project":{"id":"p_1","slug":"atlas","name":"Atlas"}}}"#
        )
        let live = try await session
        #expect(live.cwd == "/r/atlas-wt")
        #expect(live.branch == "login-flow")
        #expect(live.projectName == "Atlas")
        await h.client.stop()
    }

    @Test("a chat without a folder sends no cwd and an empty branch reads as none")
    func createWithoutFolder() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let session = h.client.createSession(profile: nil, title: nil, hidden: false)
        let sent = try await nextFrame(socket, method: "session.create")
        #expect(sent.params == .object(["source": .string("gui")]))
        reply(socket, id: sent.id, result: #"{"session_id":"rt","info":{"cwd":"/home","branch":"","project":null}}"#)
        let live = try await session
        #expect(live.cwd == "/home")
        #expect(live.branch == nil)
        #expect(live.projectName == nil)
        await h.client.stop()
    }

    @Test("projects.list is scoped to the agent and decodes folders and the active id")
    func list() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let list = h.client.projects(profile: "research")
        let sent = try await nextFrame(socket, method: "projects.list")
        #expect(sent.params == .object(["profile": .string("research")]))
        reply(socket, id: sent.id, result: #"{"projects":[\#(atlas)],"active_id":"p_1"}"#)
        let result = try await list
        #expect(result.active?.name == "Atlas")
        #expect(result.projects[0].folders[0].isPrimary)
        await h.client.stop()
    }

    @Test("the default agent is the unscoped one")
    func defaultAgentIsUnscoped() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let list = h.client.projects(profile: "default")
        let sent = try await nextFrame(socket, method: "projects.list")
        #expect(sent.params == .object([:]))
        reply(socket, id: sent.id, result: #"{"projects":[],"active_id":null}"#)
        _ = try await list
        await h.client.stop()
    }

    @Test("create sends the folders and appearance it was given, and use only when activating")
    func create() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let project = h.client.createProject(
            NewProject(
                name: "Atlas", folders: ["/r/atlas", "/r/docs"], primaryPath: "/r/atlas", description: "Mapping",
                color: "#3366FF", icon: "rocket", activate: true
            ),
            profile: nil
        )
        let sent = try await nextFrame(socket, method: "projects.create")
        #expect(sent.params == .object([
            "name": .string("Atlas"), "folders": .array([.string("/r/atlas"), .string("/r/docs")]), "primary_path": .string("/r/atlas"),
            "description": .string("Mapping"), "color": .string("#3366FF"), "icon": .string("rocket"), "use": .bool(true),
        ]))
        reply(socket, id: sent.id, result: #"{"project":\#(atlas)}"#)
        #expect(try await project.id == "p_1")
        await h.client.stop()
    }

    @Test("update sends only the changed fields; an empty string clears")
    func update() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let project = h.client.updateProject(id: "p_1", changes: ProjectChanges(name: "Atlas 2", color: ""), profile: nil)
        let sent = try await nextFrame(socket, method: "projects.update")
        #expect(sent.params == .object(["id": .string("p_1"), "name": .string("Atlas 2"), "color": .string("")]))
        reply(socket, id: sent.id, result: #"{"project":\#(atlas)}"#)
        _ = try await project
        await h.client.stop()
    }

    @Test("folders: add (optionally primary), remove and set primary")
    func folders() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let added = h.client.addProjectFolder(id: "p_1", path: "/r/docs", makePrimary: false, profile: nil)
        var sent = try await nextFrame(socket, method: "projects.add_folder")
        #expect(sent.params == .object(["id": .string("p_1"), "path": .string("/r/docs"), "is_primary": .bool(false)]))
        reply(socket, id: sent.id, result: #"{"project":\#(atlas)}"#)
        _ = try await added

        async let primary = h.client.setPrimaryFolder(id: "p_1", path: "/r/docs", profile: nil)
        sent = try await nextFrame(socket, method: "projects.set_primary")
        #expect(sent.params == .object(["id": .string("p_1"), "path": .string("/r/docs")]))
        reply(socket, id: sent.id, result: #"{"project":\#(atlas)}"#)
        _ = try await primary

        async let removed = h.client.removeProjectFolder(id: "p_1", path: "/r/docs", profile: nil)
        sent = try await nextFrame(socket, method: "projects.remove_folder")
        #expect(sent.params == .object(["id": .string("p_1"), "path": .string("/r/docs")]))
        reply(socket, id: sent.id, result: #"{"project":\#(atlas)}"#)
        _ = try await removed
        await h.client.stop()
    }

    @Test("archive, restore and delete answer the whole list")
    func archiveAndDelete() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let archived = h.client.archiveProject(id: "p_1", restore: false, profile: nil)
        var sent = try await nextFrame(socket, method: "projects.archive")
        #expect(sent.params == .object(["id": .string("p_1"), "restore": .bool(false)]))
        reply(socket, id: sent.id, result: #"{"projects":[\#(atlas.replacingOccurrences(of: "\"archived\":false", with: "\"archived\":true"))],"active_id":null}"#)
        #expect(try await archived.projects[0].archived)

        async let deleted = h.client.deleteProject(id: "p_1", profile: "research")
        sent = try await nextFrame(socket, method: "projects.delete")
        #expect(sent.params == .object(["id": .string("p_1"), "profile": .string("research")]))
        reply(socket, id: sent.id, result: #"{"projects":[],"active_id":null}"#)
        #expect(try await deleted.projects.isEmpty)
        await h.client.stop()
    }

    @Test("set_active sends no id to clear and answers the active id")
    func setActive() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let active = h.client.setActiveProject(id: nil, profile: nil)
        let sent = try await nextFrame(socket, method: "projects.set_active")
        #expect(sent.params == .object([:]))
        reply(socket, id: sent.id, result: #"{"active_id":null}"#)
        #expect(try await active == nil)
        await h.client.stop()
    }

    @Test("repo discovery decodes the found repos")
    func discover() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let repos = h.client.discoverRepos(scan: true, profile: nil)
        let sent = try await nextFrame(socket, method: "projects.discover_repos")
        #expect(sent.params == .object(["scan": .bool(true)]))
        reply(
            socket, id: sent.id,
            result: #"{"repos":[{"root":"/r/atlas","label":"atlas","sessions":9,"last_active":1794075980.17}],"#
                + #""discovery_policy":{"enabled":true,"roots":[],"exclude_paths":[]}}"#
        )
        let found = try await repos
        #expect(found.map(\.root) == ["/r/atlas"])
        #expect(found[0].sessions == 9)
        await h.client.stop()
    }

    @Test("moving a chat names it by its stored id and reads where it landed")
    func move() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let moved = h.client.moveSession(storedID: "st1", profile: "research", to: "/r/atlas")
        let sent = try await nextFrame(socket, method: "session.workspace.move")
        #expect(sent.params == .object(["session_key": .string("st1"), "cwd": .string("/r/atlas"), "profile": .string("research")]))
        reply(socket, id: sent.id, result: #"{"cwd":"/private/r/atlas","branch":"main","git_repo_root":"/private/r/atlas"}"#)
        #expect(try await moved == WorkspaceMove(cwd: "/private/r/atlas", branch: "main", gitRepoRoot: "/private/r/atlas"))
        await h.client.stop()
    }

    @Test("a refused move keeps the server's words")
    func moveRefused() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let task = Task { [client = h.client] in try await client.moveSession(storedID: "st1", profile: nil, to: "/gone") }
        let sent = try await nextFrame(socket, method: "session.workspace.move")
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"error":{"code":4017,"message":"working directory does not exist: /gone"}}"#)
        let error = await #expect(throws: GatewayError.self) { try await task.value }
        #expect(ProjectFailure(try #require(error)) == .missingFolder("working directory does not exist: /gone"))
        await h.client.stop()
    }
}
