// swiftlint:disable line_length - fixtures and scripted fakes spell out whole values
import Foundation
import HermesCore
import Synchronization

/// Scriptable `RoomServicing`: it keeps rooms, their logs and drivers in memory and behaves like the gateway where the
/// app relies on it (a send is idempotent per event id and lands in the log as `user:` + SHA-256; `groups.log` serves
/// what follows a seq; an upload is idempotent per upload id). Every call is recorded in `calls`.
final class FakeRoomService: RoomServicing {
    struct SentMessage: Equatable {
        var roomID: String
        var eventID: String
        var threadID: String
        var text: String
        var attachments: [RoomAttachment] = []
    }

    struct Upload: Equatable {
        var roomID: String
        var uploadID: String
        var name: String
        var mime: String
        var kind: RoomAttachment.Kind
        var data: Data
    }

    struct State {
        var calls: [String] = []
        var capabilities: Result<RoomCapabilities, any Error> = .success(
            RoomCapabilities(protocolVersion: 2, driver: true, methods: RoomCapabilities.requiredMethods + ["groups.stop", "groups.continue"])
        )
        var rooms: [HostedRoom] = []
        var events: [String: [RoomEvent]] = [:]
        var drivers: [String: RoomDriverStatus] = [:]
        var contexts: [String: RoomContext] = [:]
        var sent: [SentMessage] = []
        var uploads: [Upload] = []
        var logRequests: [(roomID: String, since: Int)] = []
        var answers: [(action: RoomPendingAction, choice: RoomApprovalChoice)] = []
        var retried: [RoomPendingAction] = []
        var created: [(id: String, name: String, members: [RoomMemberDraft])] = []
        var continued: [String] = []
        var cancelledCount = 1
        /// Errors by method name (`"send"`, `"state"`, `"log"`, …): thrown by every call of that method until cleared.
        var errors: [String: any Error] = [:]
        /// Errors thrown once by the next call of that method.
        var onceErrors: [String: any Error] = [:]
        var sendGate: AsyncGate?
        var listGate: AsyncGate?
        /// Held by the next `groups.log` call (after `groups.state` has answered), until the test opens it.
        var logGate: AsyncGate?
        var nextSeq: [String: Int] = [:]
    }

    private let state = Mutex(State())

    func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }
    func read<T>(_ body: (State) -> T) -> T { state.withLock { body($0) } }

    var calls: [String] { read(\.calls) }
    func count(_ call: String) -> Int { read { $0.calls.filter { $0 == call }.count } }

    // MARK: Scripting

    func seed(_ room: HostedRoom, events: [RoomEvent] = [], driver: RoomDriverStatus? = nil, context: RoomContext? = nil) {
        update { state in
            state.rooms.removeAll { $0.roomID == room.roomID }
            state.rooms.append(room)
            state.events[room.roomID] = events
            state.drivers[room.roomID] = driver
            state.contexts[room.roomID] = context
        }
    }

    func append(_ event: RoomEvent) {
        update { $0.events[event.roomID, default: []].append(event) }
    }

    private func record(_ call: String, failing key: String? = nil) throws {
        let failure: (any Error)? = state.withLock { state in
            state.calls.append(call)
            guard let key else { return nil }
            if let once = state.onceErrors.removeValue(forKey: key) { return once }
            return state.errors[key]
        }
        if let failure { throw failure }
    }

    private static let gone = GatewayError.rpc(code: 4114, message: "hosted room not found")

    private func room(_ id: String, in state: State) throws -> HostedRoom {
        guard var room = state.rooms.first(where: { $0.roomID == id }) else { throw Self.gone }
        room.latestSeq = state.events[id]?.last?.seq ?? 0
        return room
    }

    // MARK: RoomServicing

    func roomCapabilities() async throws -> RoomCapabilities {
        try record("capabilities")
        return try state.withLock { try $0.capabilities.get() }
    }

    func listRooms() async throws -> [HostedRoom] {
        try record("list", failing: "list")
        let listed = state.withLock { state in state.rooms.compactMap { try? room($0.roomID, in: state) } }
        // The answer is read when the call is made and delivered when the gate opens: a poll that started before a change.
        await state.withLock { $0.listGate }?.wait()
        return listed
    }

    func createRoom(id: String, name: String, members: [RoomMemberDraft]) async throws -> HostedRoom {
        try record("create", failing: "create")
        return state.withLock { state in
            state.created.append((id, name, members))
            let room = HostedRoom(
                roomID: id, name: name,
                members: members.map { RoomMember(memberID: $0.profile, profile: $0.profile, handle: $0.handle, displayName: $0.displayName) },
                revision: 1, createdAt: Date(timeIntervalSince1970: 1_000), updatedAt: Date(timeIntervalSince1970: 1_000)
            )
            state.rooms.append(room)
            state.events[id] = []
            return room
        }
    }

    func roomState(id: String) async throws -> RoomState {
        try record("state", failing: "state")
        return try state.withLock { state in
            RoomState(room: try room(id, in: state), driver: state.drivers[id], context: state.contexts[id])
        }
    }

    func roomLog(id: String, since: Int, limit: Int?) async throws -> RoomLogPage {
        try record("log", failing: "log")
        let gate = state.withLock { state -> AsyncGate? in
            defer { state.logGate = nil }
            return state.logGate
        }
        await gate?.wait()
        return try state.withLock { state in
            _ = try room(id, in: state)
            state.logRequests.append((id, since))
            let all = state.events[id] ?? []
            let events = all.filter { $0.seq > since }
            return RoomLogPage(events: events, cursor: events.last?.seq ?? since, latestSeq: all.last?.seq ?? 0, hasMore: false)
        }
    }

    func sendToRoom(id: String, eventID: String, threadID: String, text: String, attachments: [RoomAttachment]) async throws -> RoomSendReceipt {
        try record("send")
        let gate = state.withLock { state -> AsyncGate? in
            defer { state.sendGate = nil }
            return state.sendGate
        }
        await gate?.wait()
        if let failure = state.withLock({ state in state.onceErrors.removeValue(forKey: "send") ?? state.errors["send"] }) { throw failure }
        return try state.withLock { state in
            _ = try room(id, in: state)
            state.sent.append(SentMessage(roomID: id, eventID: eventID, threadID: threadID, text: text, attachments: attachments))
            let loggedID = RoomEvent.loggedUserEventID(forClientID: eventID)
            if let existing = state.events[id]?.first(where: { $0.eventID == loggedID }) {
                return RoomSendReceipt(event: existing)
            }
            let seq = (state.events[id]?.last?.seq ?? 0) + 1
            var payload: [String: JSONValue] = ["text": .string(text), "thread_id": .string(threadID)]
            if !attachments.isEmpty { payload["attachments"] = .array(attachments.map(\.wireJSON)) }
            let event = RoomEvent(
                roomID: id, seq: seq, eventID: loggedID, kind: .messageUser, actor: RoomActor(kind: .user, id: "desktop"),
                payload: .object(payload), createdAt: Date(timeIntervalSince1970: Double(seq))
            )
            state.events[id, default: []].append(event)
            return RoomSendReceipt(event: event)
        }
    }

    func uploadRoomAttachment(
        id: String, uploadID: String, name: String, mime: String, kind: RoomAttachment.Kind, data: Data
    ) async throws -> RoomAttachment {
        try record("upload", failing: "upload")
        return try state.withLock { state in
            _ = try room(id, in: state)
            if !state.uploads.contains(where: { $0.uploadID == uploadID }) {
                state.uploads.append(Upload(roomID: id, uploadID: uploadID, name: name, mime: mime, kind: kind, data: data))
            }
            return RoomAttachment(attachmentID: "att_\(uploadID)", kind: kind, name: name, mime: mime, size: data.count)
        }
    }

    func stopRoom(id: String) async throws -> Int {
        try record("stop", failing: "stop")
        return state.withLock { state in
            state.drivers[id] = RoomDriverStatus(running: true, working: false)
            return state.cancelledCount
        }
    }

    func continueRoom(id: String, discussionEventID: String) async throws {
        try record("continue", failing: "continue")
        state.withLock { state in
            state.continued.append(discussionEventID)
            let seq = (state.events[id]?.last?.seq ?? 0) + 1
            state.events[id, default: []].append(RoomEvent(
                roomID: id, seq: seq, eventID: "dcontinue:\(discussionEventID):\(seq)", kind: .roomContinued, actor: RoomActor(kind: .gateway, id: "g"),
                payload: .object(["discussion_event_id": .string(discussionEventID), "grant": .number(1)])
            ))
        }
    }

    func retryRoomAction(id: String, action: RoomPendingAction) async throws {
        try record("retry", failing: "retry")
        state.withLock { state in
            state.retried.append(action)
            state.drivers[id]?.pendingActions.removeAll { $0.id == action.id }
        }
    }

    func answerRoomApproval(id: String, action: RoomPendingAction, choice: RoomApprovalChoice) async throws {
        try record("approve", failing: "approve")
        state.withLock { state in
            state.answers.append((action, choice))
            state.drivers[id]?.pendingActions.removeAll { $0.id == action.id }
        }
    }

    func renameRoom(id: String, name: String, eventID: String) async throws -> HostedRoom {
        try record("rename", failing: "rename")
        return try state.withLock { state in
            guard let index = state.rooms.firstIndex(where: { $0.roomID == id }) else { throw Self.gone }
            state.rooms[index].name = name
            return try room(id, in: state)
        }
    }

    func setRoomContext(id: String, context: RoomContext, eventID: String) async throws -> RoomContext {
        try record("context", failing: "context")
        state.withLock { $0.contexts[id] = context }
        return context
    }

    func disbandRoom(id: String) async throws {
        try record("disband", failing: "disband")
        state.withLock { state in
            state.rooms.removeAll { $0.roomID == id }
        }
    }
}

// MARK: - Event builders

enum RoomEventFixture {
    static let user = RoomActor(kind: .user, id: "desktop")
    static let gateway = RoomActor(kind: .gateway, id: "install:g")

    static func userMessage(_ room: String, seq: Int, text: String, thread: String = "t1", id: String? = nil) -> RoomEvent {
        RoomEvent(
            roomID: room, seq: seq, eventID: id ?? "user:\(seq)", kind: .messageUser, actor: user,
            payload: .object(["text": .string(text), "thread_id": .string(thread)]), createdAt: Date(timeIntervalSince1970: Double(seq))
        )
    }

    static func memberMessage(_ room: String, seq: Int, member: String, text: String, thread: String = "t1", discussion: String = "user:1") -> RoomEvent {
        RoomEvent(
            roomID: room, seq: seq, eventID: "m:\(seq)", kind: .messageMember, actor: RoomActor(kind: .member, id: member, profile: member),
            payload: .object([
                "text": .string(text), "thread_id": .string(thread), "member_id": .string(member),
                "discussion_event_id": .string(discussion), "round_index": .number(0),
            ]),
            createdAt: Date(timeIntervalSince1970: Double(seq))
        )
    }

    static func activity(_ room: String, seq: Int, status: String, reason: String, thread: String = "t1", discussion: String = "user:1") -> RoomEvent {
        RoomEvent(
            roomID: room, seq: seq, eventID: "a:\(seq)", kind: .roomActivity, actor: gateway,
            payload: .object([
                "status": .string(status), "reason_code": .string(reason), "thread_id": .string(thread), "discussion_event_id": .string(discussion),
            ]),
            createdAt: Date(timeIntervalSince1970: Double(seq))
        )
    }

    static func failure(_ room: String, seq: Int, member: String, error: String, discussion: String = "user:1") -> RoomEvent {
        RoomEvent(
            roomID: room, seq: seq, eventID: "f:\(seq)", kind: .turnFailed, actor: gateway,
            payload: .object(["member_id": .string(member), "error": .string(error), "discussion_event_id": .string(discussion)]),
            createdAt: Date(timeIntervalSince1970: Double(seq))
        )
    }

    static func approval(member: String, request: String = "req1", command: String = "rm -rf /tmp/x") -> RoomPendingAction {
        RoomPendingAction(
            kind: .approval, memberID: member, taskID: "dtask:\(member)", executionGeneration: 1, requestID: request,
            approval: RoomApprovalPrompt(command: command, description: "deletes files", choices: [.once, .deny], requestID: request)
        )
    }

    static func room(_ id: String = "r1", name: String = "Launch", members: [String] = ["scout", "scribe"], updated: Double = 100) -> HostedRoom {
        HostedRoom(
            roomID: id, name: name,
            members: members.map { RoomMember(memberID: $0, profile: $0, handle: $0) },
            revision: 1, createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: updated)
        )
    }
}
// swiftlint:enable line_length
