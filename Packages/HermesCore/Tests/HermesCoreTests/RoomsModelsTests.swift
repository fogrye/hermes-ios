// swiftlint:disable line_length - test rows spell out whole payloads
import Foundation
import Testing
@testable import HermesCore

/// Rooms decoded from frames captured live from a Hermes 0.23.0 dashboard (`Fixtures/rooms-*.json`).
@Suite("Room models")
struct RoomsModelsTests {
    private func json(_ name: String) throws -> JSONValue { try Fixture.decode(JSONValue.self, from: "rooms-\(name)") }
    private func events(_ name: String) throws -> [RoomEvent] { RoomLogPage(json: try json(name)).events }
    private func state(_ name: String) throws -> RoomState { try #require(RoomState(json: try json(name))) }

    // MARK: Capabilities and rooms

    @Test("capabilities: the driver runs and every method the app needs exists")
    func capabilities() throws {
        let capabilities = RoomCapabilities(json: try json("capabilities"))
        #expect(capabilities.protocolVersion == 2)
        #expect(capabilities.driver)
        #expect(capabilities.maxLogLimit == 500)
        #expect(capabilities.supports("groups.continue"))
        #expect(capabilities.isUsable)
    }

    @Test("a gateway without the driver, or without a needed method, does not offer rooms")
    func unusable() {
        #expect(!RoomCapabilities(driver: false, methods: RoomCapabilities.requiredMethods).isUsable)
        #expect(!RoomCapabilities(driver: true, methods: ["groups.list"]).isUsable)
        #expect(!RoomCapabilities(json: .object([:])).isUsable)
    }

    @Test("a created room carries its roster with member ids, profiles and handles")
    func createdRoom() throws {
        let room = try #require(try json("create")["room"].flatMap(HostedRoom.init(json:)))
        #expect(room.name == "Probe room")
        #expect(room.members.map(\.handle) == ["scout", "scribe"])
        #expect(room.members.map(\.profile) == ["scout", "scribe"])
        #expect(room.revision == 1)
        #expect(room.authorityEpoch == 1)
        #expect(room.disbandedAt == nil)
        #expect(room.createdAt != nil)
    }

    @Test("the list keeps disbanded rooms apart by their timestamp")
    func listWithDisbanded() throws {
        let rooms = try #require(try json("list-include-disbanded")["rooms"]?.arrayValue).compactMap(HostedRoom.init(json:))
        #expect(rooms.count == 12)
        #expect(rooms.filter { $0.disbandedAt != nil }.count == 10)
        let live = try #require(try json("list")["rooms"]?.arrayValue).compactMap(HostedRoom.init(json:))
        #expect(live.map(\.name) == ["Probe room"])
        #expect(live[0].latestSeq == 0)
    }

    @Test("legacy member rows lend each other their fields; a row with none is dropped")
    func legacyMembers() {
        let room = HostedRoom(json: .object([
            "room_id": .string("r"), "name": .string("Old"),
            "members": .array([
                .object(["profile": .string("scout")]),
                .object(["handle": .string("ledger"), "display_name": .string("Ledger")]),
                .object(["member_id": .string("m3")]),
                .object([:]),
            ]),
        ]))
        #expect(room?.members.map(\.memberID) == ["scout", "ledger", "m3"])
        #expect(room?.members.map(\.handle) == ["scout", "ledger", "m3"])
        #expect(room?.members[1].displayName == "Ledger")
        #expect(HostedRoom(json: .object(["name": .string("no id")])) == nil)
    }

    @Test("the roster row Desktop sends: the profile is the member id, the target local; the primary bot is @hermes")
    func memberDraft() throws {
        let draft = RoomMemberDraft(profile: "scout", handle: "scout")
        #expect(draft.wireJSON == .object([
            "member_id": .string("scout"), "profile": .string("scout"), "handle": .string("scout"),
            "target": .object(["kind": .string("local"), "profile": .string("scout")]),
        ]))
        #expect(RoomMemberDraft.handle(forProfile: "default") == "hermes")
        #expect(RoomMemberDraft.handle(forProfile: "ledger") == "ledger")
    }

    @Test("the log's id for the user's message is user: and the SHA-256 of the id the client sent (captured live)")
    func loggedUserEventID() throws {
        let sent = try json("send")
        let clientID = try #require(sent["client_event_id"]?.stringValue)
        #expect(RoomEvent.loggedUserEventID(forClientID: clientID) == sent["event"]?["event_id"]?.stringValue)
        #expect(RoomEvent.loggedUserEventID(forClientID: clientID).hasPrefix("user:"))
    }

    // MARK: State

    @Test("a running room: one member works, nothing waits")
    func runningState() throws {
        let state = try #require(RoomState(json: try json("state-running-slow")))
        let driver = try #require(state.driver)
        #expect(driver.working && driver.isActive)
        #expect(driver.memberActivity.map(\.memberID) == ["scout"])
        #expect(driver.memberActivity[0].isRunning)
        #expect(driver.memberActivity[0].roundIndex == 0)
        #expect(driver.memberActivity[0].startedAt != nil)
        #expect(driver.maxRounds == 3 && driver.maxContinues == 5)
        #expect(driver.pendingActions.isEmpty)
        #expect(state.context == RoomContext())
    }

    @Test("a settled room is idle")
    func settledState() throws {
        let driver = try #require(try state("state-settled").driver)
        #expect(!driver.working && !driver.isActive && !driver.blocked)
        #expect(driver.counts["settled"] == 2)
    }

    @Test("a member's command approval is a pending action with the exact request id and the choices on offer")
    func approvalState() throws {
        let driver = try #require(try state("state-approval").driver)
        let action = try #require(driver.approvals.first)
        #expect(driver.approvals.count == 1 && driver.retries.isEmpty)
        #expect(action.memberID == "scout")
        #expect(action.executionGeneration == 1)
        #expect(action.requestID == action.approval?.requestID)
        #expect(action.approval?.command == "chmod -R 777 /tmp/hermes-approve-probe-dir")
        #expect(action.approval?.description == "world/other-writable permissions")
        #expect(action.approval?.choices == [.once, .deny])
        #expect(action.allowsApprovingOnce && action.allowsDenying)
        #expect(driver.memberActivity.first?.tool == "terminal")
    }

    @Test("Allow once needs the exact request and a command (or the description of a labelled tool); deny only the request")
    func approvalRules() {
        func action(command: String, description: String = "", request: String? = "r1", prompt: String? = "r1") -> RoomPendingAction {
            RoomPendingAction(
                kind: .approval, memberID: "m", taskID: "t", executionGeneration: 1, requestID: request,
                approval: RoomApprovalPrompt(command: command, description: description, choices: [.once, .deny], requestID: prompt)
            )
        }
        #expect(action(command: "ls").allowsApprovingOnce)
        #expect(!action(command: "").allowsApprovingOnce)
        #expect(!action(command: "", description: "does things").allowsApprovingOnce)
        #expect(!action(command: "<patch> (file.txt)").allowsApprovingOnce)
        #expect(action(command: "<patch> (file.txt)", description: "edit file.txt").allowsApprovingOnce)
        #expect(!action(command: "ls", request: "r1", prompt: "other").allowsApprovingOnce)
        #expect(!action(command: "ls", request: nil, prompt: nil).allowsApprovingOnce)
        #expect(action(command: "").allowsDenying)
        #expect(!action(command: "ls", request: nil, prompt: nil).allowsDenying)
        let onlyDeny = RoomPendingAction(
            kind: .approval, memberID: "m", taskID: "t", executionGeneration: 1, requestID: "r",
            approval: RoomApprovalPrompt(command: "ls", choices: [.deny], requestID: "r")
        )
        #expect(!onlyDeny.allowsApprovingOnce && onlyDeny.allowsDenying)
    }

    @Test("a room's context: purpose, notes and routing")
    func context() throws {
        let state = try #require(RoomState(json: try json("state-context")))
        #expect(state.room.name == "Renamed room")
        #expect(state.context == RoomContext(purpose: "Plan the launch", notes: "Be brief", routing: .everyone))
        #expect(state.context?.notesByteCount == 8)
        let lead = RoomContext(json: .object(["purpose": .string(""), "notes": .string(""), "routing": .string("lead"), "lead_member_id": .string("scout")]))
        #expect(lead.routing == .lead && lead.leadMemberID == "scout")
        #expect(RoomContext(json: .object(["routing": .string("telepathy")])).routing == .everyone)
    }

    @Test("a driver that is down sends no driver status")
    func noDriver() throws {
        let state = RoomState(json: .object([
            "room": .object(["room_id": .string("r"), "name": .string("x"), "members": .array([])]),
            "driver_status": .null, "context": .null,
        ]))
        #expect(state?.driver == nil && state?.context == nil)
    }

    // MARK: Log

    @Test("the log decodes users, members, gateway bookkeeping and system events with their payloads")
    func logEvents() throws {
        let page = RoomLogPage(json: try json("log-everyone"))
        #expect(page.events.map(\.kind) == [.messageUser, .messageMember, .turnSettled, .messageMember, .turnSettled, .roomActivity])
        #expect(page.cursor == 6 && page.latestSeq == 6 && !page.hasMore)
        let user = page.events[0]
        #expect(user.actor == RoomActor(kind: .user, id: "desktop"))
        #expect(user.text == "hello team" && user.threadID != nil)
        let reply = page.events[1]
        #expect(reply.actor.kind == .member && reply.actor.profile == "scout")
        #expect(reply.memberID == "scout" && reply.roundIndex == 0)
        #expect(reply.discussionEventID == user.eventID && reply.threadID == user.threadID)
        let settled = page.events[2]
        #expect(!settled.passed && settled.actor.kind == .gateway)
        #expect(page.events[5].activityStatus == "settled" && page.events[5].reasonCode == "silent_round")
    }

    @Test("unknown kinds and rows without a seq do not break a page")
    func tolerantLog() {
        let page = RoomLogPage(json: .object([
            "events": .array([
                .object(["seq": .number(1), "event_id": .string("a"), "kind": .string("future.kind"), "actor": .object(["kind": .string("robot"), "id": .string("x")])]),
                .object(["event_id": .string("no-seq")]),
            ]),
            "latest_seq": .number(9),
        ]))
        #expect(page.events.map(\.kind) == [.other("future.kind")])
        #expect(page.events[0].actor.kind == .other("robot"))
        #expect(page.cursor == 1 && page.latestSeq == 9)
    }

    @Test("failures name the cause; the failed member shows no reply")
    func failedTurn() throws {
        let failed = try #require(try events("log-failed").first { $0.kind == .turnFailed })
        #expect(failed.memberID == "scribe")
        #expect(failed.detail == "HTTP 401: Incorrect API key provided: mock")
        #expect(failed.reasonCode == "provider_auth_or_access")
    }

    @Test("failures of RPC calls: a room that is gone, an approval that is no longer pending")
    func failureReading() {
        #expect(RoomFailure.isGone(GatewayError.rpc(code: 4114, message: "hosted room not found")))
        #expect(RoomFailure.isGone(GatewayError.rpc(code: 5116, message: "hosted room not found")))
        #expect(!RoomFailure.isGone(GatewayError.rpc(code: 5111, message: "members must contain between 2 and 6 entries")))
        #expect(!RoomFailure.isGone(GatewayError.timeout(method: "groups.state")))
        #expect(RoomFailure.isStale(GatewayError.rpc(code: 5119, message: "room approval is no longer pending")))
        #expect(RoomFailure.isStale(GatewayError.rpc(code: 5118, message: "no retryable room task matches task_id")))
        #expect(!RoomFailure.isStale(GatewayError.notConnected))
    }
}
// swiftlint:enable line_length
