// swiftlint:disable line_length - test frames spell out whole requests
import Foundation
import HermesCore
import Testing
@testable import HermesGateway

/// Rooms over the socket: the encoding of each `groups.*` request and the decoding of answers captured from a live
/// Hermes 0.23.0 dashboard (`Fixtures/rooms-*.json`).
@Suite("GatewayClient – rooms", .serialized, .timeLimit(.minutes(1)))
struct GatewayClientRoomsTests {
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

    /// The captured answer as one line (a frame is one line on the wire; the fixtures are pretty-printed).
    private func fixture(_ name: String) throws -> String {
        let value = try JSONDecoder().decode(JSONValue.self, from: Fixture.data("rooms-\(name).json"))
        return try #require(String(data: JSONEncoder().encode(value), encoding: .utf8))
    }

    private let roomID = "2bdc8931-1706-4541-80ce-3718131c9855"

    @Test("capabilities ask groups.capabilities and decode the methods")
    func capabilities() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.roomCapabilities()
        let sent = try await nextFrame(socket, method: "groups.capabilities")
        #expect(sent.params == .object([:]))
        reply(socket, id: sent.id, result: try fixture("capabilities"))
        let capabilities = try await result
        #expect(capabilities.isUsable && capabilities.protocolVersion == 2)
        await h.client.stop()
    }

    @Test("the list follows next_offset until the last page")
    func listPages() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.listRooms()
        let first = try await nextFrame(socket, method: "groups.list")
        #expect(first.params == .object(["limit": .number(100), "offset": .number(0)]))
        let room = try fixture("create")
        let page = try #require(JSONDecoder().decode(JSONValue.self, from: Data(room.utf8))["room"])
        let row = try #require(String(data: JSONEncoder().encode(page), encoding: .utf8))
        reply(socket, id: first.id, result: #"{"rooms":[\#(row)],"next_offset":1}"#)
        let second = try await nextFrame(socket, method: "groups.list", number: 2)
        #expect(second.params == .object(["limit": .number(100), "offset": .number(1)]))
        reply(socket, id: second.id, result: #"{"rooms":[],"next_offset":null}"#)
        #expect(try await result.map(\.name) == ["Probe room"])
        await h.client.stop()
    }

    @Test("a list whose cursor does not advance fails instead of looping")
    func listCursorStuck() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.listRooms()
        let first = try await nextFrame(socket, method: "groups.list")
        reply(socket, id: first.id, result: #"{"rooms":[],"next_offset":0}"#)
        do {
            _ = try await result
            Issue.record("expected a failure")
        } catch {
            #expect(error as? GatewayError == .decoding("groups.list: the next offset does not advance"))
        }
        await h.client.stop()
    }

    @Test("create sends Desktop's roster rows and decodes the room")
    func create() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.createRoom(
            id: roomID, name: "Probe room",
            members: [RoomMemberDraft(profile: "scout", handle: "scout"), RoomMemberDraft(profile: "default", handle: "hermes", displayName: "Hermes")]
        )
        let sent = try await nextFrame(socket, method: "groups.create")
        #expect(sent.params["room_id"] == .string(roomID) && sent.params["name"] == .string("Probe room"))
        let rows = try #require(sent.params["members"]?.arrayValue)
        #expect(rows[0] == RoomMemberDraft(profile: "scout", handle: "scout").wireJSON)
        #expect(rows[1]["handle"] == .string("hermes") && rows[1]["profile"] == .string("default") && rows[1]["display_name"] == .string("Hermes"))
        reply(socket, id: sent.id, result: try fixture("create"))
        #expect(try await result.members.map(\.handle) == ["scout", "scribe"])
        await h.client.stop()
    }

    @Test("a refused roster surfaces the server's reason")
    func createRefused() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.createRoom(id: roomID, name: "x", members: [RoomMemberDraft(profile: "scout", handle: "scout")])
        let sent = try await nextFrame(socket, method: "groups.create")
        let refusal = try JSONDecoder().decode(JSONValue.self, from: Fixture.data("rooms-create-error-members.json"))
        let code = try #require(refusal["code"]?.intValue)
        let message = try #require(refusal["message"]?.stringValue)
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"error":{"code":\#(code),"message":"\#(message)"}}"#)
        do {
            _ = try await result
            Issue.record("expected a failure")
        } catch {
            #expect(error as? GatewayError == .rpc(code: 5111, message: "members must contain between 2 and 6 entries"))
        }
        await h.client.stop()
    }

    @Test("state decodes the driver's pending approval")
    func state() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.roomState(id: roomID)
        let sent = try await nextFrame(socket, method: "groups.state")
        #expect(sent.params == .object(["room_id": .string(roomID)]))
        reply(socket, id: sent.id, result: try fixture("state-approval"))
        let state = try await result
        #expect(state.driver?.approvals.count == 1)
        #expect(state.driver?.working == true)
        await h.client.stop()
    }

    @Test("the log is read from a seq with an optional limit")
    func log() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.roomLog(id: roomID, since: 4, limit: 200)
        let sent = try await nextFrame(socket, method: "groups.log")
        #expect(sent.params == .object(["room_id": .string(roomID), "since_seq": .number(4), "limit": .number(200)]))
        reply(socket, id: sent.id, result: try fixture("log-member-reply"))
        let page = try await result
        #expect(page.events.first?.kind == .messageUser)
        #expect(page.events.contains { $0.kind == .messageMember })
        #expect(page.cursor == page.events.last?.seq)

        async let unlimited = h.client.roomLog(id: roomID, since: 0, limit: nil)
        let again = try await nextFrame(socket, method: "groups.log", number: 2)
        #expect(again.params == .object(["room_id": .string(roomID), "since_seq": .number(0)]))
        reply(socket, id: again.id, result: #"{"events":[],"cursor":0,"latest_seq":0,"has_more":false}"#)
        #expect(try await unlimited.events.isEmpty)
        await h.client.stop()
    }

    @Test("a log answer without events is an error, not an empty room")
    func logWithoutEvents() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.roomLog(id: roomID, since: 0, limit: nil)
        let sent = try await nextFrame(socket, method: "groups.log")
        reply(socket, id: sent.id, result: "{}")
        do {
            _ = try await result
            Issue.record("expected a failure")
        } catch {
            #expect(error as? GatewayError == .decoding("groups.log: missing events"))
        }
        await h.client.stop()
    }

    @Test("send carries the event id (the idempotency key), the text and the topic")
    func send() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.sendToRoom(
            id: roomID, eventID: "c2c27832", threadID: "c2c27832", text: "@scout hello there", attachments: []
        )
        let sent = try await nextFrame(socket, method: "groups.send")
        #expect(sent.params == .object([
            "room_id": .string(roomID), "event_id": .string("c2c27832"),
            "payload": .object(["text": .string("@scout hello there"), "thread_id": .string("c2c27832")]),
        ]))
        reply(socket, id: sent.id, result: try fixture("send"))
        let receipt = try await result
        #expect(receipt.event.kind == .messageUser && receipt.event.text == "@scout hello there")
        #expect(receipt.accepted && receipt.driverStarted)
        await h.client.stop()
    }

    @Test("a send to a room that is gone fails with the server's words")
    func sendToGoneRoom() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.sendToRoom(id: roomID, eventID: "e", threadID: "e", text: "hi", attachments: [])
        let sent = try await nextFrame(socket, method: "groups.send")
        socket.push(#"{"jsonrpc":"2.0","id":\#(sent.id),"error":{"code":4111,"message":"hosted room not found","data":{"admitted":false}}}"#)
        do {
            _ = try await result
            Issue.record("expected a failure")
        } catch {
            #expect(RoomFailure.isGone(error))
        }
        await h.client.stop()
    }

    // Shapes captured from a live 0.23.0 dashboard: the upload receipt carries more than the manifest takes, and the
    // log holds the manifest exactly as it was sent.
    private static let uploadReceipt = """
    {"attachment_id":"att_1fb28c653535b0a143a54f51c14953a5","kind":"pdf","name":"note.pdf","size":24,"mime":"application/pdf",\
     "sha256":"3a52e30927458dc0cf598b62b2ea6d2c78ca986e16c19d6c0b62fda202877478","state":"uploaded","created_at":1794472829.38,"idempotent":false}
    """

    @Test("an upload sends the file as base64 under its own id and answers the stored file")
    func upload() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.uploadRoomAttachment(
            id: roomID, uploadID: "u-1", name: "note.pdf", mime: "application/pdf", kind: .pdf, data: Data("pdf".utf8)
        )
        let sent = try await nextFrame(socket, method: "groups.attachment.upload")
        #expect(sent.params == .object([
            "room_id": .string(roomID), "upload_id": .string("u-1"), "kind": .string("pdf"), "name": .string("note.pdf"),
            "mime": .string("application/pdf"), "data_base64": .string(Data("pdf".utf8).base64EncodedString()),
        ]))
        reply(socket, id: sent.id, result: Self.uploadReceipt)
        let stored = try await result
        #expect(stored == RoomAttachment(
            attachmentID: "att_1fb28c653535b0a143a54f51c14953a5", kind: .pdf, name: "note.pdf", mime: "application/pdf", size: 24
        ))
        await h.client.stop()
    }

    @Test("an upload answer without an attachment id is an error")
    func uploadWithoutAnID() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let result = h.client.uploadRoomAttachment(
            id: roomID, uploadID: "u-1", name: "a.txt", mime: "text/plain", kind: .file, data: Data()
        )
        let sent = try await nextFrame(socket, method: "groups.attachment.upload")
        reply(socket, id: sent.id, result: "{}")
        do {
            _ = try await result
            Issue.record("expected a failure")
        } catch {
            #expect(error as? GatewayError == .decoding("groups.attachment.upload: missing attachment"))
        }
        await h.client.stop()
    }

    @Test("a message with files sends the manifest with exactly the five fields")
    func sendWithAttachments() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let file = RoomAttachment(
            attachmentID: "att_1fb28c653535b0a143a54f51c14953a5", kind: .pdf, name: "note.pdf", mime: "application/pdf", size: 24
        )
        async let result = h.client.sendToRoom(id: roomID, eventID: "e1", threadID: "e1", text: "see attached", attachments: [file])
        let sent = try await nextFrame(socket, method: "groups.send")
        #expect(sent.params == .object([
            "room_id": .string(roomID), "event_id": .string("e1"),
            "payload": .object([
                "text": .string("see attached"), "thread_id": .string("e1"),
                "attachments": .array([.object([
                    "attachment_id": .string(file.attachmentID), "kind": .string("pdf"), "name": .string("note.pdf"),
                    "mime": .string("application/pdf"), "size": .number(24),
                ])]),
            ]),
        ]))
        let event = """
        {"room_id":"\(roomID)","seq":15,"event_id":"user:3abe","kind":"message.user","actor":{"id":"desktop","kind":"user"},\
         "payload":{"attachments":[{"attachment_id":"\(file.attachmentID)","kind":"pdf","mime":"application/pdf","name":"note.pdf","size":24}],\
                    "text":"see attached","thread_id":"e1"},"created_at":1794472829.4}
        """
        reply(socket, id: sent.id, result: #"{"event":\#(event),"accepted":true,"driver_started":true}"#)
        let receipt = try await result
        #expect(receipt.event.attachments == [file])
        await h.client.stop()
    }

    @Test("stop answers how many turns it cancelled; continue names the discussion")
    func stopAndContinue() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let cancelled = h.client.stopRoom(id: roomID)
        let stop = try await nextFrame(socket, method: "groups.stop")
        #expect(stop.params == .object(["room_id": .string(roomID)]))
        reply(socket, id: stop.id, result: try fixture("stop-result"))
        #expect(try await cancelled == 1)

        async let resumed: Void = h.client.continueRoom(id: roomID, discussionEventID: "user:abc")
        let sent = try await nextFrame(socket, method: "groups.continue")
        #expect(sent.params == .object(["room_id": .string(roomID), "discussion_event_id": .string("user:abc")]))
        reply(socket, id: sent.id, result: try fixture("continue-result"))
        try await resumed
        await h.client.stop()
    }

    @Test("an approval answer carries the exact attempt and request; a pending action without them is refused locally")
    func approve() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let action = RoomPendingAction(
            kind: .approval, memberID: "scout", taskID: "dtask:1", executionGeneration: 1, requestID: "req1",
            approval: RoomApprovalPrompt(command: "ls", choices: [.once, .deny], requestID: "req1")
        )
        async let answered: Void = h.client.answerRoomApproval(id: roomID, action: action, choice: .deny)
        let sent = try await nextFrame(socket, method: "groups.approve")
        #expect(sent.params == .object([
            "room_id": .string(roomID), "member_id": .string("scout"), "task_id": .string("dtask:1"),
            "execution_generation": .number(1), "choice": .string("deny"), "request_id": .string("req1"),
        ]))
        reply(socket, id: sent.id, result: try fixture("approve-result"))
        try await answered

        let incomplete = RoomPendingAction(kind: .approval, memberID: "scout", taskID: "dtask:1")
        await #expect(throws: GatewayError.decoding("groups.approve: the pending action carries no request")) {
            try await h.client.answerRoomApproval(id: roomID, action: incomplete, choice: .once)
        }
        await h.client.stop()
    }

    @Test("retry names the task and, when known, the member and generation")
    func retry() async throws {
        let h = Harness()
        let socket = try await h.connect()
        let action = RoomPendingAction(kind: .retry, memberID: "scout", taskID: "dtask:2", executionGeneration: 3)
        async let retried: Void = h.client.retryRoomAction(id: roomID, action: action)
        let sent = try await nextFrame(socket, method: "groups.retry")
        #expect(sent.params == .object([
            "room_id": .string(roomID), "task_id": .string("dtask:2"), "member_id": .string("scout"), "execution_generation": .number(3),
        ]))
        reply(socket, id: sent.id, result: #"{"retried":true,"task":{}}"#)
        try await retried
        await h.client.stop()
    }

    @Test("rename and context are idempotent by event id and return what the server holds")
    func renameAndContext() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let renamed = h.client.renameRoom(id: roomID, name: "Renamed room", eventID: "ev1")
        let rename = try await nextFrame(socket, method: "groups.rename")
        #expect(rename.params == .object(["room_id": .string(roomID), "event_id": .string("ev1"), "name": .string("Renamed room")]))
        reply(socket, id: rename.id, result: try fixture("rename-result"))
        #expect(try await renamed.name == "Renamed room")

        async let stored = h.client.setRoomContext(
            id: roomID, context: RoomContext(purpose: "Plan the launch", notes: "Be brief", routing: .lead, leadMemberID: "scout"), eventID: "ev2"
        )
        let context = try await nextFrame(socket, method: "groups.context")
        #expect(context.params == .object([
            "room_id": .string(roomID), "event_id": .string("ev2"), "purpose": .string("Plan the launch"), "notes": .string("Be brief"),
            "routing": .string("lead"), "lead_member_id": .string("scout"),
        ]))
        reply(socket, id: context.id, result: try fixture("context-result"))
        #expect(try await stored == RoomContext(purpose: "Plan the launch", notes: "Be brief", routing: .lead, leadMemberID: "scout"))

        async let dropped = h.client.setRoomContext(id: roomID, context: RoomContext(routing: .everyone, leadMemberID: "scout"), eventID: "ev3")
        let everyone = try await nextFrame(socket, method: "groups.context", number: 2)
        #expect(everyone.params["lead_member_id"] == .string(""))
        reply(socket, id: everyone.id, result: #"{"context":{"purpose":"","notes":"","routing":"everyone","lead_member_id":""}}"#)
        #expect(try await dropped.routing == .everyone)
        await h.client.stop()
    }

    @Test("disband asks groups.disband")
    func disband() async throws {
        let h = Harness()
        let socket = try await h.connect()
        async let gone: Void = h.client.disbandRoom(id: roomID)
        let sent = try await nextFrame(socket, method: "groups.disband")
        #expect(sent.params == .object(["room_id": .string(roomID)]))
        reply(socket, id: sent.id, result: try fixture("disband-result"))
        try await gone
        await h.client.stop()
    }
}
// swiftlint:enable line_length
