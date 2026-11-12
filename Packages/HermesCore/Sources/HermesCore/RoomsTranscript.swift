import Foundation

// What a room shows, derived from its log: one transcript with the user's and the members' messages in arrival order,
// the system rows worth reading (failures, Stop, the cap, routing), whether the room is paused at its cap and whether a
// member addressed the user. Pure: the room screen, the rooms list and the tests all read it, so they cannot disagree.

/// A message of the user.
public struct RoomUserMessage: Hashable, Sendable, Identifiable {
    public var eventID: String
    public var seq: Int
    public var threadID: String?
    /// Empty for a message that holds only files.
    public var text: String
    public var attachments: [RoomAttachment]
    public var date: Date?

    public var id: String { eventID }

    public init(eventID: String, seq: Int, threadID: String?, text: String, attachments: [RoomAttachment] = [], date: Date?) {
        self.eventID = eventID
        self.seq = seq
        self.threadID = threadID
        self.text = text
        self.attachments = attachments
        self.date = date
    }
}

/// A reply of a member.
public struct RoomMemberMessage: Hashable, Sendable, Identifiable {
    public var eventID: String
    public var seq: Int
    public var memberID: String
    public var threadID: String?
    public var text: String
    public var date: Date?
    public var roundIndex: Int?

    public var id: String { eventID }

    public init(eventID: String, seq: Int, memberID: String, threadID: String?, text: String, date: Date?, roundIndex: Int? = nil) {
        self.eventID = eventID
        self.seq = seq
        self.memberID = memberID
        self.threadID = threadID
        self.text = text
        self.date = date
        self.roundIndex = roundIndex
    }
}

/// A system row between the messages.
public struct RoomNotice: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        /// A member's turn failed; `reason` is the first line of the error.
        case memberFailed(memberID: String, reason: String?)
        /// The user pressed Stop.
        case stopped
        /// A cap paused the discussion (`max_messages` or `max_rounds`).
        case paused(reasonCode: String?)
        /// The user let the discussion go on (`grant` counts the Continues).
        case continued(grant: Int)
        /// The router or the lead picked who answers a message that named nobody.
        case assigned(memberIDs: [String])
        case renamed(name: String)
        case contextChanged
        case membersChanged
        case disbanded
    }

    public var eventID: String
    public var seq: Int
    public var kind: Kind
    public var date: Date?

    public var id: String { eventID }

    public init(eventID: String, seq: Int, kind: Kind, date: Date?) {
        self.eventID = eventID
        self.seq = seq
        self.kind = kind
        self.date = date
    }
}

/// A discussion paused at its cap: `groups.continue` takes its id.
public struct RoomPause: Hashable, Sendable {
    public var discussionEventID: String
    public var threadID: String?
    /// `max_messages` or `max_rounds`.
    public var reasonCode: String?
    /// The number the next Continue takes (1-based).
    public var nextGrant: Int

    public init(discussionEventID: String, threadID: String?, reasonCode: String?, nextGrant: Int) {
        self.discussionEventID = discussionEventID
        self.threadID = threadID
        self.reasonCode = reasonCode
        self.nextGrant = nextGrant
    }
}

/// The newest message, for the rooms list.
public struct RoomMessagePreview: Hashable, Sendable {
    /// `nil`: the user wrote it.
    public var memberID: String?
    public var text: String
    public var date: Date?

    public init(memberID: String?, text: String, date: Date?) {
        self.memberID = memberID
        self.text = text
        self.date = date
    }
}

public struct RoomTranscript: Hashable, Sendable {
    public enum Item: Hashable, Sendable, Identifiable {
        case user(RoomUserMessage)
        case member(RoomMemberMessage)
        case notice(RoomNotice)

        public var id: String {
            switch self {
            case let .user(message): message.id
            case let .member(message): message.id
            case let .notice(notice): "notice:" + notice.id
            }
        }

        public var seq: Int {
            switch self {
            case let .user(message): message.seq
            case let .member(message): message.seq
            case let .notice(notice): notice.seq
            }
        }
    }

    public var items: [Item]
    /// The discussion that waits for a Continue, when one does.
    public var pause: RoomPause?
    /// A member addressed the user (`@user`) after the user's last message in that topic.
    public var needsYou: Bool
    /// The newest message of the user or a member.
    public var lastMessage: RoomMessagePreview?
    /// Members whose latest turn in the newest discussion failed, with the first line of the error.
    public var failures: [String: String]
    public var latestSeq: Int

    /// The most Continues one discussion takes when the server does not say (`MAX_DISCUSSION_CONTINUES`).
    public static let defaultMaxContinues = 5

    public init(events: [RoomEvent], maxContinues: Int? = nil) {
        var items: [Item] = []
        var lastMessage: RoomMessagePreview?
        for event in events {
            switch event.kind {
            case .messageUser:
                let attachments = event.attachments
                guard let text = event.text ?? (attachments.isEmpty ? nil : "") else { continue }
                items.append(.user(RoomUserMessage(
                    eventID: event.eventID, seq: event.seq, threadID: event.threadID, text: text, attachments: attachments,
                    date: event.createdAt
                )))
                lastMessage = RoomMessagePreview(
                    memberID: nil, text: text.isEmpty ? attachments.map(\.name).joined(separator: ", ") : text, date: event.createdAt
                )
            case .messageMember:
                guard let text = event.text else { continue }
                let memberID = event.memberID ?? event.actor.id
                items.append(.member(RoomMemberMessage(
                    eventID: event.eventID, seq: event.seq, memberID: memberID, threadID: event.threadID, text: text,
                    date: event.createdAt, roundIndex: event.roundIndex
                )))
                lastMessage = RoomMessagePreview(memberID: memberID, text: text, date: event.createdAt)
            default:
                if let notice = Self.notice(for: event) { items.append(.notice(notice)) }
            }
        }
        self.items = items
        self.lastMessage = lastMessage
        pause = Self.pause(in: events, maxContinues: maxContinues ?? Self.defaultMaxContinues)
        needsYou = Self.needsYou(in: events)
        failures = Self.failures(in: events)
        latestSeq = events.last?.seq ?? 0
    }

    private static func notice(for event: RoomEvent) -> RoomNotice? {
        let kind: RoomNotice.Kind
        switch event.kind {
        case .turnFailed:
            kind = .memberFailed(memberID: event.memberID ?? "", reason: firstLine(of: event.detail))
        case .roomStopRequested:
            kind = .stopped
        case .roomActivity:
            guard event.activityStatus == "bounded" else { return nil }
            kind = .paused(reasonCode: event.reasonCode)
        case .roomContinued:
            kind = .continued(grant: event.payload["grant"]?.intValue ?? 1)
        case .roomAssignment:
            let picked = event.routedMemberIDs
            guard !picked.isEmpty else { return nil }
            kind = .assigned(memberIDs: picked)
        case .roomRouted:
            let picked = event.routedMemberIDs
            guard !event.routedToEveryone, !picked.isEmpty else { return nil }
            kind = .assigned(memberIDs: picked)
        case .roomRenamed:
            guard let name = event.newName else { return nil }
            kind = .renamed(name: name)
        case .roomContextSet:
            kind = .contextChanged
        case .roomMembersChanged:
            kind = .membersChanged
        case .roomDisbanded:
            kind = .disbanded
        default:
            return nil
        }
        return RoomNotice(eventID: event.eventID, seq: event.seq, kind: kind, date: event.createdAt)
    }

    private static func firstLine(of text: String?) -> String? {
        text?.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    /// The discussion whose latest outcome is the cap and that no Stop, Continue or newer message of its topic moved on
    /// (`gateway/hosted_room_router.py: paused_discussion`).
    private static func pause(in events: [RoomEvent], maxContinues: Int) -> RoomPause? {
        let bounded = events.last { $0.kind == .roomActivity && $0.activityStatus == "bounded" && $0.discussionEventID != nil }
        guard let bounded, let discussion = bounded.discussionEventID else { return nil }
        var grants = 0
        for event in events where event.kind == .roomContinued && event.discussionEventID == discussion {
            if event.seq > bounded.seq { return nil }
            grants += 1
        }
        let sourceSeq = events.first { $0.eventID == discussion }?.seq ?? 0
        if events.contains(where: { $0.kind == .roomStopRequested && $0.seq > sourceSeq }) { return nil }
        if events.contains(where: { $0.kind == .messageUser && $0.seq > bounded.seq && $0.threadID == bounded.threadID }) { return nil }
        guard grants < maxContinues else { return nil }
        return RoomPause(discussionEventID: discussion, threadID: bounded.threadID, reasonCode: bounded.reasonCode, nextGrant: grants + 1)
    }

    /// The newest member message mentions `@user` and the user has not written in its topic since.
    private static func needsYou(in events: [RoomEvent]) -> Bool {
        guard let index = events.lastIndex(where: { $0.kind == .messageMember }), let text = events[index].text,
              RoomMentions.addressesUser(text)
        else { return false }
        let thread = events[index].threadID
        return !events[(index + 1)...].contains { $0.kind == .messageUser && $0.threadID == thread }
    }

    private static func failures(in events: [RoomEvent]) -> [String: String] {
        guard let discussion = events.last(where: { $0.kind == .messageUser })?.eventID else { return [:] }
        var failures: [String: String] = [:]
        for event in events where event.discussionEventID == discussion {
            guard let member = event.memberID else { continue }
            switch event.kind {
            case .turnFailed: failures[member] = firstLine(of: event.detail) ?? "The turn failed"
            case .turnSettled, .turnCancelled: failures[member] = nil
            default: break
            }
        }
        return failures
    }
}

// MARK: - Mentions

/// `@handle` parsing: who a message is for, and the composer's autocomplete.
public enum RoomMentions {
    /// Who answers a message.
    public enum Audience: Hashable, Sendable {
        /// Nobody named, or `@all` / `@everyone`.
        case everyone
        case members([RoomMember])
    }

    /// The broadcast handles.
    public static let broadcastHandles: Set<String> = ["all", "everyone"]

    /// Every `@word` as the server reads it: not preceded by a word character or `@` (an e-mail address is not a
    /// mention), starting with a letter or digit and continuing over letters, digits and `._:-`. Trailing punctuation
    /// belongs to the sentence (`@scout.` names `scout`). Scanned by hand: lookbehind is not supported by Swift's Regex.
    private static func mentions(in text: String) -> [(range: Range<String.Index>, handle: String)] {
        var found: [(range: Range<String.Index>, handle: String)] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "@" else {
                index = text.index(after: index)
                continue
            }
            let before = index > text.startIndex ? text[text.index(before: index)] : nil
            var end = text.index(after: index)
            let blocked = before.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "@" } ?? false
            guard !blocked, end < text.endIndex, text[end].isASCII, text[end].isLetter || text[end].isNumber else {
                index = end
                continue
            }
            while end < text.endIndex, text[end].isASCII, text[end].isLetter || text[end].isNumber || "._:-".contains(text[end]) {
                end = text.index(after: end)
            }
            var word = String(text[text.index(after: index)..<end])
            while let last = word.last, ".:-_".contains(last) {
                word.removeLast()
                end = text.index(before: end)
            }
            found.append((index..<end, word))
            index = end
        }
        return found
    }

    /// Handles mentioned in `text`, lowercased, without trailing punctuation.
    public static func handles(in text: String) -> [String] {
        mentions(in: text).map { $0.handle.lowercased() }
    }

    /// The text ranges of every mention (`@handle` included), for highlighting.
    public static func ranges(in text: String) -> [Range<String.Index>] {
        mentions(in: text).map(\.range)
    }

    /// Who the message goes to: the mentioned members, everyone when nobody (or `@all` / `@everyone`) is named. A
    /// mention of someone who is not in the room names nobody.
    public static func audience(of text: String, members: [RoomMember]) -> Audience {
        let mentioned = handles(in: text)
        if mentioned.contains(where: broadcastHandles.contains) { return .everyone }
        let picked = members.filter { member in mentioned.contains(member.handle.lowercased()) }
        return picked.isEmpty ? .everyone : .members(picked)
    }

    /// A member asks the user something (`@user`).
    public static func addressesUser(_ text: String) -> Bool { handles(in: text).contains("user") }

    /// The `@query` the user is typing at the end of `text`: the part after the `@`, or `nil` when the last word is not a
    /// mention in progress.
    public static func pendingQuery(in text: String) -> String? {
        guard let last = text.last, !last.isWhitespace, let word = text.split(whereSeparator: \.isWhitespace).last,
              word.hasPrefix("@")
        else { return nil }
        let query = word.dropFirst()
        guard query.allSatisfy({ $0.isLetter || $0.isNumber || "._:-".contains($0) }) else { return nil }
        return String(query)
    }

    /// Members the pending `@query` completes to, in roster order.
    public static func suggestions(for query: String, members: [RoomMember]) -> [RoomMember] {
        let needle = query.lowercased()
        return members.filter { member in
            needle.isEmpty || member.handle.lowercased().hasPrefix(needle)
                || (member.displayName?.lowercased().hasPrefix(needle) ?? false)
                || member.profile.lowercased().hasPrefix(needle)
        }
    }

    /// `text` with the mention in progress replaced by `@handle ` (appended when none is pending).
    public static func completing(_ text: String, with handle: String) -> String {
        guard pendingQuery(in: text) != nil, let at = text.lastIndex(of: "@") else {
            return text + (text.isEmpty || text.last?.isWhitespace == true ? "" : " ") + "@\(handle) "
        }
        return String(text[..<at]) + "@\(handle) "
    }
}
