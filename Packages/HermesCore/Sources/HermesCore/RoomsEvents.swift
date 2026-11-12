import CryptoKit
import Foundation

// The room log: an append-only, monotonically numbered event list (`groups.log`). There are no live room events on the
// socket (verified against a live 0.23.0 dashboard): clients read the log from their last `seq` and `groups.state`.

/// Who wrote an event.
public struct RoomActor: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case user
        case member
        case gateway
        case system
        case other(String)

        init(wire: String) {
            switch wire {
            case "user": self = .user
            case "member": self = .member
            case "gateway": self = .gateway
            case "system": self = .system
            default: self = .other(wire)
            }
        }
    }

    public var kind: Kind
    /// `desktop` for the user, the member id for a member, the gateway install id for turn bookkeeping.
    public var id: String
    public var profile: String?
    public var displayName: String?

    public init(kind: Kind, id: String, profile: String? = nil, displayName: String? = nil) {
        self.kind = kind
        self.id = id
        self.profile = profile
        self.displayName = displayName
    }

    init(json: JSONValue?) {
        let json = json ?? .null
        self.init(
            kind: Kind(wire: json["kind"]?.stringValue ?? ""),
            id: json["id"]?.stringValue ?? "",
            profile: json.roomText("profile"),
            displayName: json.roomText("display_name")
        )
    }
}

/// One log entry (`RoomEvent` of the contract).
public struct RoomEvent: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case messageUser
        case messageMember
        case turnStarted
        case turnSettled
        case turnFailed
        case turnCancelled
        case turnDeferred
        case turnReassigned
        case roomActivity
        case roomAssignment
        case roomRouted
        case roomContinued
        case roomStopRequested
        case memberUnavailable
        case roomCreated
        case roomRenamed
        case roomContextSet
        case roomMembersChanged
        case roomDisbanded
        /// Anything else (authority changes, kinds a newer server adds).
        case other(String)

        init(wire: String) {
            switch wire {
            case "message.user": self = .messageUser
            case "message.member": self = .messageMember
            case "turn.started": self = .turnStarted
            case "turn.settled": self = .turnSettled
            case "turn.failed": self = .turnFailed
            case "turn.cancelled": self = .turnCancelled
            case "turn.deferred": self = .turnDeferred
            case "turn.reassigned": self = .turnReassigned
            case "room.activity": self = .roomActivity
            case "room.assignment": self = .roomAssignment
            case "room.routed": self = .roomRouted
            case "room.continued": self = .roomContinued
            case "room.stop_requested": self = .roomStopRequested
            case "member.unavailable": self = .memberUnavailable
            case "room.created": self = .roomCreated
            case "room.renamed": self = .roomRenamed
            case "room.context_set": self = .roomContextSet
            case "room.members_changed": self = .roomMembersChanged
            case "room.disbanded": self = .roomDisbanded
            default: self = .other(wire)
            }
        }
    }

    public var roomID: String
    /// Position in the room's log; strictly increasing.
    public var seq: Int
    public var eventID: String
    public var kind: Kind
    public var actor: RoomActor
    public var payload: JSONValue
    public var createdAt: Date?

    public var id: String { eventID }

    public init(
        roomID: String, seq: Int, eventID: String, kind: Kind, actor: RoomActor, payload: JSONValue = .object([:]), createdAt: Date? = nil
    ) {
        self.roomID = roomID
        self.seq = seq
        self.eventID = eventID
        self.kind = kind
        self.actor = actor
        self.payload = payload
        self.createdAt = createdAt
    }

    /// `nil` for a row without a sequence number or id: such a row cannot be placed in the log.
    public init?(json: JSONValue) {
        guard let seq = json["seq"]?.intValue, let eventID = json.roomText("event_id") else { return nil }
        self.init(
            roomID: json["room_id"]?.stringValue ?? "",
            seq: seq,
            eventID: eventID,
            kind: Kind(wire: json["kind"]?.stringValue ?? ""),
            actor: RoomActor(json: json["actor"]),
            payload: json["payload"] ?? .object([:]),
            createdAt: json.roomDate("created_at")
        )
    }

    /// The id the log gives a user message sent with `groups.send(event_id:)`: `user:` and the SHA-256 of the client's id,
    /// so a client knows which log row is its own message (and a resend of the id cannot post twice).
    public static func loggedUserEventID(forClientID clientID: String) -> String {
        "user:" + SHA256.hash(data: Data(clientID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Payload accessors

    /// A message's text.
    public var text: String? { payload.roomText("text") }
    /// The topic a message belongs to; every turn it triggers carries it too.
    public var threadID: String? { payload.roomText("thread_id") }
    /// The user message that started the discussion a turn belongs to.
    public var discussionEventID: String? { payload.roomText("discussion_event_id") }
    /// The member a turn event or message belongs to.
    public var memberID: String? { payload.roomText("member_id") }
    public var roundIndex: Int? { payload["round_index"]?.intValue }
    public var reasonCode: String? { payload.roomText("reason_code") }
    /// `turn.settled`: the member passed (spoke nothing) instead of replying.
    public var passed: Bool { payload["passed"]?.boolValue ?? false }
    /// `turn.failed`: the error text; `turn.cancelled` / `turn.deferred`: the reason.
    public var detail: String? { payload.roomText("error") ?? payload.roomText("reason") }
    /// A message's files, as the manifest `groups.send` committed them (a message without any has none).
    public var attachments: [RoomAttachment] { (payload["attachments"]?.arrayValue ?? []).compactMap(RoomAttachment.init(json:)) }
    /// `room.activity`: `settled` (the discussion is over) or `bounded` (a cap paused it).
    public var activityStatus: String? { payload.roomText("status") }
    /// `room.routed` / `room.assignment`: who the router or lead picked.
    public var routedMemberIDs: [String] { (payload["member_ids"]?.arrayValue ?? []).compactMap(\.stringValue) }
    /// `room.routed`: the router could not decide and everyone answers.
    public var routedToEveryone: Bool { payload["everyone"]?.boolValue ?? false }
    /// `room.renamed`: the new name.
    public var newName: String? { payload.roomText("name") }
}

/// One page of `groups.log`.
public struct RoomLogPage: Hashable, Sendable {
    public var events: [RoomEvent]
    /// The seq to ask for next (`since_seq`).
    public var cursor: Int
    public var latestSeq: Int
    public var hasMore: Bool

    public init(events: [RoomEvent], cursor: Int, latestSeq: Int, hasMore: Bool = false) {
        self.events = events
        self.cursor = cursor
        self.latestSeq = latestSeq
        self.hasMore = hasMore
    }

    public init(json: JSONValue) {
        let events = (json["events"]?.arrayValue ?? []).compactMap(RoomEvent.init(json:))
        self.init(
            events: events,
            cursor: json["cursor"]?.intValue ?? events.last?.seq ?? 0,
            latestSeq: json["latest_seq"]?.intValue ?? events.last?.seq ?? 0,
            hasMore: json["has_more"]?.boolValue ?? false
        )
    }
}

/// `groups.send`'s answer: the user's message as the log holds it.
public struct RoomSendReceipt: Hashable, Sendable {
    public var event: RoomEvent
    /// The server admitted the message (`false` only if a server refuses without an error).
    public var accepted: Bool
    /// The room driver took the message up.
    public var driverStarted: Bool

    public init(event: RoomEvent, accepted: Bool = true, driverStarted: Bool = true) {
        self.event = event
        self.accepted = accepted
        self.driverStarted = driverStarted
    }
}
