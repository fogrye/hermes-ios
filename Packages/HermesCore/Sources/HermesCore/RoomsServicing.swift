import Foundation

/// The group-chat calls of the gateway (`groups.*`). Rooms are read by polling: there are no live room events on the
/// socket, so a client asks `roomLog(since:)` for what is new and `roomState` for what the driver is doing.
public protocol RoomServicing: Sendable {
    /// `groups.capabilities`: whether the gateway hosts rooms.
    func roomCapabilities() async throws -> RoomCapabilities

    /// Every live room, all pages, newest change first.
    func listRooms() async throws -> [HostedRoom]

    /// `groups.create`: 2–6 local bots. `id` is the client-chosen room id (a UUID).
    func createRoom(id: String, name: String, members: [RoomMemberDraft]) async throws -> HostedRoom

    func roomState(id: String) async throws -> RoomState

    /// The events after `since` (0: from the start), at most `limit` of them (the server's cap when `nil`).
    func roomLog(id: String, since: Int, limit: Int?) async throws -> RoomLogPage

    /// `groups.send`: idempotent per `eventID` (a resend of the same id posts once), so an uncertain send may be repeated.
    /// `threadID` names the topic (a new message starts one: its own event id). `attachments` are files already stored
    /// with `uploadRoomAttachment`; a message may hold files and no text.
    func sendToRoom(
        id: String, eventID: String, threadID: String, text: String, attachments: [RoomAttachment]
    ) async throws -> RoomSendReceipt

    /// `groups.attachment.upload`: stores one file for the next message of the room. Idempotent per `uploadID` (the same
    /// id answers the same stored file), so an upload may be repeated after an uncertain answer.
    func uploadRoomAttachment(
        id: String, uploadID: String, name: String, mime: String, kind: RoomAttachment.Kind, data: Data
    ) async throws -> RoomAttachment

    /// `groups.stop`: cancels the running and queued turns; answers how many were cancelled.
    @discardableResult
    func stopRoom(id: String) async throws -> Int

    /// `groups.continue`: one more budget of rounds and messages for a discussion paused at its cap.
    func continueRoom(id: String, discussionEventID: String) async throws

    /// `groups.retry` of a stalled attempt the driver offers (`pending_actions` of kind `retry`).
    func retryRoomAction(id: String, action: RoomPendingAction) async throws

    /// `groups.approve`: the user's answer to a member's command approval.
    func answerRoomApproval(id: String, action: RoomPendingAction, choice: RoomApprovalChoice) async throws

    /// `groups.rename`; answers the room as renamed. `eventID` makes a repeat idempotent.
    func renameRoom(id: String, name: String, eventID: String) async throws -> HostedRoom

    /// `groups.context`: purpose, shared notes and routing.
    func setRoomContext(id: String, context: RoomContext, eventID: String) async throws -> RoomContext

    /// `groups.disband`: the room is gone for every client.
    func disbandRoom(id: String) async throws
}

/// Reading the failures of room calls.
public enum RoomFailure {
    /// The room does not exist (any more): disbanded elsewhere, or never was. The server words it `hosted room not
    /// found` under a different code for every method.
    public static func isGone(_ error: any Error) -> Bool {
        guard case let GatewayError.rpc(_, message) = error else { return false }
        return message.localizedCaseInsensitiveContains("room not found")
    }

    /// An approval or retry that someone else (or the clock) already settled.
    public static func isStale(_ error: any Error) -> Bool {
        guard case let GatewayError.rpc(_, message) = error else { return false }
        return message.localizedCaseInsensitiveContains("no longer pending")
            || message.localizedCaseInsensitiveContains("no retryable room task")
    }
}
