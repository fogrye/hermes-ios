import Foundation
import HermesCore

// MARK: - RoomServicing

extension GatewayClient: RoomServicing {
    public func roomCapabilities() async throws -> RoomCapabilities {
        RoomCapabilities(json: try await call("groups.capabilities", .object([:])))
    }

    /// `groups.list` pages by `offset` (`next_offset` is `null` on the last page).
    public func listRooms() async throws -> [HostedRoom] {
        var rooms: [HostedRoom] = []
        var offset = 0
        while true {
            let page = try await call("groups.list", .object(["limit": .number(100), "offset": .number(Double(offset))]))
            guard let rows = page["rooms"]?.arrayValue else { throw GatewayError.decoding("groups.list: missing rooms") }
            rooms.append(contentsOf: rows.compactMap(HostedRoom.init(json:)))
            guard let next = page["next_offset"]?.intValue else { return rooms }
            guard next > offset else { throw GatewayError.decoding("groups.list: the next offset does not advance") }
            offset = next
        }
    }

    public func createRoom(id: String, name: String, members: [RoomMemberDraft]) async throws -> HostedRoom {
        let result = try await call("groups.create", .object([
            "room_id": .string(id), "name": .string(name), "members": .array(members.map(\.wireJSON)),
        ]))
        return try Self.room(in: result, method: "groups.create")
    }

    public func roomState(id: String) async throws -> RoomState {
        let result = try await call("groups.state", .object(["room_id": .string(id)]))
        guard let state = RoomState(json: result) else { throw GatewayError.decoding("groups.state: unexpected result") }
        return state
    }

    public func roomLog(id: String, since: Int, limit: Int?) async throws -> RoomLogPage {
        var params: [String: JSONValue] = ["room_id": .string(id), "since_seq": .number(Double(since))]
        if let limit { params["limit"] = .number(Double(limit)) }
        let result = try await call("groups.log", .object(params))
        guard result["events"]?.arrayValue != nil else { throw GatewayError.decoding("groups.log: missing events") }
        return RoomLogPage(json: result)
    }

    public func sendToRoom(
        id: String, eventID: String, threadID: String, text: String, attachments: [RoomAttachment]
    ) async throws -> RoomSendReceipt {
        var payload: [String: JSONValue] = ["text": .string(text), "thread_id": .string(threadID)]
        if !attachments.isEmpty { payload["attachments"] = .array(attachments.map(\.wireJSON)) }
        let result = try await call("groups.send", .object([
            "room_id": .string(id), "event_id": .string(eventID), "payload": .object(payload),
        ]))
        guard let event = result["event"].flatMap(RoomEvent.init(json:)) else { throw GatewayError.decoding("groups.send: missing event") }
        return RoomSendReceipt(
            event: event, accepted: result["accepted"]?.boolValue ?? true, driverStarted: result["driver_started"]?.boolValue ?? true
        )
    }

    public func uploadRoomAttachment(
        id: String, uploadID: String, name: String, mime: String, kind: RoomAttachment.Kind, data: Data
    ) async throws -> RoomAttachment {
        let result = try await call("groups.attachment.upload", .object([
            "room_id": .string(id), "upload_id": .string(uploadID), "kind": .string(kind.rawValue),
            "name": .string(name), "mime": .string(mime), "data_base64": .string(data.base64EncodedString()),
        ]))
        guard let attachment = RoomAttachment(json: result) else {
            throw GatewayError.decoding("groups.attachment.upload: missing attachment")
        }
        return attachment
    }

    @discardableResult
    public func stopRoom(id: String) async throws -> Int {
        let result = try await call("groups.stop", .object(["room_id": .string(id)]))
        return result["cancelled"]?.intValue ?? 0
    }

    public func continueRoom(id: String, discussionEventID: String) async throws {
        _ = try await call("groups.continue", .object(["room_id": .string(id), "discussion_event_id": .string(discussionEventID)]))
    }

    public func retryRoomAction(id: String, action: RoomPendingAction) async throws {
        var params: [String: JSONValue] = ["room_id": .string(id), "task_id": .string(action.taskID)]
        if !action.memberID.isEmpty { params["member_id"] = .string(action.memberID) }
        if let generation = action.executionGeneration { params["execution_generation"] = .number(Double(generation)) }
        _ = try await call("groups.retry", .object(params))
    }

    public func answerRoomApproval(id: String, action: RoomPendingAction, choice: RoomApprovalChoice) async throws {
        guard let requestID = action.requestID, let generation = action.executionGeneration else {
            throw GatewayError.decoding("groups.approve: the pending action carries no request")
        }
        _ = try await call("groups.approve", .object([
            "room_id": .string(id), "member_id": .string(action.memberID), "task_id": .string(action.taskID),
            "execution_generation": .number(Double(generation)), "choice": .string(choice.rawValue), "request_id": .string(requestID),
        ]))
    }

    public func renameRoom(id: String, name: String, eventID: String) async throws -> HostedRoom {
        let result = try await call("groups.rename", .object(["room_id": .string(id), "event_id": .string(eventID), "name": .string(name)]))
        return try Self.room(in: result, method: "groups.rename")
    }

    public func setRoomContext(id: String, context: RoomContext, eventID: String) async throws -> RoomContext {
        let params: [String: JSONValue] = [
            "room_id": .string(id), "event_id": .string(eventID),
            "purpose": .string(context.purpose), "notes": .string(context.notes),
            "routing": .string(context.routing.rawValue),
            "lead_member_id": .string(context.routing == .lead ? context.leadMemberID ?? "" : ""),
        ]
        let result = try await call("groups.context", .object(params))
        guard let echoed = result["context"] else { throw GatewayError.decoding("groups.context: missing context") }
        return RoomContext(json: echoed)
    }

    public func disbandRoom(id: String) async throws {
        _ = try await call("groups.disband", .object(["room_id": .string(id)]))
    }

    private static func room(in result: JSONValue, method: String) throws -> HostedRoom {
        guard let room = result["room"].flatMap(HostedRoom.init(json:)) else { throw GatewayError.decoding("\(method): missing room") }
        return room
    }
}
