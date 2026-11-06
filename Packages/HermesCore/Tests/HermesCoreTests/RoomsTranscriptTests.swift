// swiftlint:disable line_length - test rows spell out whole log events
import Foundation
import Testing
@testable import HermesCore

/// The transcript derived from logs captured live from a Hermes 0.23.0 dashboard (`Fixtures/rooms-*.json`).
@Suite("Room transcript")
struct RoomsTranscriptTests {
    private func events(_ name: String) throws -> [RoomEvent] {
        RoomLogPage(json: try Fixture.decode(JSONValue.self, from: "rooms-\(name)")).events
    }

    private let members = [RoomMember(memberID: "scout", profile: "scout", handle: "scout"), RoomMember(memberID: "scribe", profile: "scribe", handle: "scribe")]

    @Test("a conversation reads in arrival order: the user, then each member's reply; bookkeeping stays out")
    func conversation() throws {
        let transcript = RoomTranscript(events: try events("log-everyone"))
        #expect(transcript.items.count == 3)
        guard case let .user(user) = transcript.items[0], case let .member(first) = transcript.items[1], case let .member(second) = transcript.items[2]
        else { Issue.record("expected user, member, member"); return }
        #expect(user.text == "hello team")
        #expect([first.memberID, second.memberID] == ["scout", "scribe"])
        #expect(first.text == "scout: ack hello team")
        #expect(transcript.latestSeq == 6)
        #expect(transcript.lastMessage?.memberID == "scribe")
        #expect(transcript.lastMessage?.text == "scribe: ack hello team")
        #expect(transcript.pause == nil && !transcript.needsYou && transcript.failures.isEmpty)
    }

    @Test("a failed turn is a row naming the member and the cause, and marks the member as failed")
    func failure() throws {
        let transcript = RoomTranscript(events: try events("log-failed"))
        #expect(transcript.items.count == 2)
        guard case let .notice(notice) = transcript.items[1] else { Issue.record("expected a notice"); return }
        #expect(notice.kind == .memberFailed(memberID: "scribe", reason: "HTTP 401: Incorrect API key provided: mock"))
        #expect(transcript.failures == ["scribe": "HTTP 401: Incorrect API key provided: mock"])
    }

    @Test("Stop shows a row; the cancelled turn adds nothing")
    func stop() throws {
        let transcript = RoomTranscript(events: try events("log-stopped"))
        let kinds = transcript.items.compactMap { item -> RoomNotice.Kind? in
            if case let .notice(notice) = item { notice.kind } else { nil }
        }
        #expect(kinds == [.stopped])
        #expect(transcript.pause == nil)
    }

    @Test("a discussion stopped at its cap waits for Continue; the row says which cap")
    func pausedAtCap() throws {
        let log = try events("log-capped")
        let transcript = RoomTranscript(events: log)
        let discussion = try #require(log.last?.discussionEventID)
        #expect(transcript.pause == RoomPause(discussionEventID: discussion, threadID: log[0].threadID, reasonCode: "max_messages", nextGrant: 1))
        guard case let .notice(notice) = try #require(transcript.items.last) else { Issue.record("expected a notice"); return }
        #expect(notice.kind == .paused(reasonCode: "max_messages"))
    }

    @Test("after Continue the discussion runs on and pauses again with the next grant")
    func continued() throws {
        let log = try events("log-continued")
        #expect(RoomTranscript(events: Array(log.prefix(7))).pause == nil)
        let transcript = RoomTranscript(events: log)
        #expect(transcript.pause?.nextGrant == 2)
        let kinds = transcript.items.compactMap { item -> RoomNotice.Kind? in
            if case let .notice(notice) = item { notice.kind } else { nil }
        }
        #expect(kinds == [.paused(reasonCode: "max_messages"), .continued(grant: 1), .paused(reasonCode: "max_messages")])
    }

    @Test("the last allowed Continue leaves nothing to continue")
    func continuesExhausted() throws {
        #expect(RoomTranscript(events: try events("log-continued"), maxContinues: 1).pause == nil)
    }

    @Test("a new message in the paused topic, or a Stop, moves on: nothing waits any more")
    func pauseSuperseded() throws {
        var log = try events("log-capped")
        let thread = try #require(log[0].threadID)
        var newer = log
        newer.append(RoomEvent(roomID: "r", seq: 7, eventID: "u2", kind: .messageUser, actor: RoomActor(kind: .user, id: "desktop"), payload: .object(["text": .string("again"), "thread_id": .string(thread)])))
        #expect(RoomTranscript(events: newer).pause == nil)
        var otherTopic = log
        otherTopic.append(RoomEvent(roomID: "r", seq: 7, eventID: "u3", kind: .messageUser, actor: RoomActor(kind: .user, id: "desktop"), payload: .object(["text": .string("else"), "thread_id": .string("other")])))
        #expect(RoomTranscript(events: otherTopic).pause != nil)
        log.append(RoomEvent(roomID: "r", seq: 7, eventID: "s", kind: .roomStopRequested, actor: RoomActor(kind: .gateway, id: "g"), payload: .object(["cancel_id": .string("c")])))
        #expect(RoomTranscript(events: log).pause == nil)
    }

    @Test("administration shows as rows: rename and context")
    func administration() throws {
        let kinds = RoomTranscript(events: try events("log-admin")).items.compactMap { item -> RoomNotice.Kind? in
            if case let .notice(notice) = item { notice.kind } else { nil }
        }
        #expect(kinds == [.renamed(name: "Renamed room"), .contextChanged, .contextChanged])
    }

    @Test("a member that asks the user something needs the user until the user writes in that topic")
    func needsYou() {
        func event(_ seq: Int, _ kind: RoomEvent.Kind, _ text: String, thread: String = "t") -> RoomEvent {
            RoomEvent(
                roomID: "r", seq: seq, eventID: "e\(seq)", kind: kind, actor: RoomActor(kind: kind == .messageUser ? .user : .member, id: "scout"),
                payload: .object(["text": .string(text), "thread_id": .string(thread), "member_id": .string("scout")])
            )
        }
        let asked = [event(1, .messageUser, "plan it"), event(2, .messageMember, "Which date? @user")]
        #expect(RoomTranscript(events: asked).needsYou)
        #expect(!RoomTranscript(events: asked + [event(3, .messageUser, "Friday")]).needsYou)
        #expect(RoomTranscript(events: asked + [event(3, .messageUser, "other", thread: "u")]).needsYou)
        #expect(!RoomTranscript(events: [event(1, .messageMember, "mail me at a@user.com")]).needsYou)
    }

    @Test("routing: a router or lead pick is a row; everyone is not")
    func routing() {
        let actor = RoomActor(kind: .gateway, id: "g")
        let picked = RoomEvent(roomID: "r", seq: 1, eventID: "a", kind: .roomRouted, actor: actor, payload: .object(["member_ids": .array([.string("scribe")]), "everyone": .bool(false), "fallback": .bool(false)]))
        let everyone = RoomEvent(roomID: "r", seq: 2, eventID: "b", kind: .roomRouted, actor: actor, payload: .object(["member_ids": .array([]), "everyone": .bool(true), "fallback": .bool(true)]))
        let lead = RoomEvent(roomID: "r", seq: 3, eventID: "c", kind: .roomAssignment, actor: actor, payload: .object(["member_ids": .array([.string("scout"), .string("scribe")])]))
        let kinds = RoomTranscript(events: [picked, everyone, lead]).items.compactMap { item -> RoomNotice.Kind? in
            if case let .notice(notice) = item { notice.kind } else { nil }
        }
        #expect(kinds == [.assigned(memberIDs: ["scribe"]), .assigned(memberIDs: ["scout", "scribe"])])
    }

    // MARK: Mentions

    @Test("a message goes to the members it names; nobody named, @all or @everyone means everyone")
    func audience() {
        #expect(RoomMentions.audience(of: "@scout take a look", members: members) == .members([members[0]]))
        #expect(RoomMentions.audience(of: "@Scribe and @scout.", members: members) == .members(members))
        #expect(RoomMentions.audience(of: "hello", members: members) == .everyone)
        #expect(RoomMentions.audience(of: "@all hello @scout", members: members) == .everyone)
        #expect(RoomMentions.audience(of: "@everyone", members: members) == .everyone)
        #expect(RoomMentions.audience(of: "@nobody there", members: members) == .everyone)
        #expect(RoomMentions.audience(of: "write to a@scout.com", members: members) == .everyone)
    }

    @Test("mention ranges cover @handle without the sentence's punctuation")
    func ranges() {
        let text = "hi @scout, ask @scribe. Not mail@x.io or @@bad"
        #expect(RoomMentions.ranges(in: text).map { String(text[$0]) } == ["@scout", "@scribe"])
        #expect(RoomMentions.handles(in: text) == ["scout", "scribe"])
    }

    @Test("the autocomplete follows the word being typed and completes it")
    func autocomplete() {
        #expect(RoomMentions.pendingQuery(in: "hello @sc") == "sc")
        #expect(RoomMentions.pendingQuery(in: "hello @")?.isEmpty == true)
        #expect(RoomMentions.pendingQuery(in: "hello @scout ") == nil)
        #expect(RoomMentions.pendingQuery(in: "hello") == nil)
        #expect(RoomMentions.pendingQuery(in: "line\n@sc") == "sc")
        #expect(RoomMentions.suggestions(for: "sc", members: members).map(\.handle) == ["scout", "scribe"])
        #expect(RoomMentions.suggestions(for: "scr", members: members).map(\.handle) == ["scribe"])
        #expect(RoomMentions.suggestions(for: "", members: members).count == 2)
        #expect(RoomMentions.completing("hello @sc", with: "scout") == "hello @scout ")
        #expect(RoomMentions.completing("hello", with: "scout") == "hello @scout ")
        #expect(RoomMentions.completing("", with: "scout") == "@scout ")
    }
}
// swiftlint:enable line_length
