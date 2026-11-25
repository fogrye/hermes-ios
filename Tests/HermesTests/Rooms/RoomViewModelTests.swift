// swiftlint:disable line_length - fixtures and scripted fakes spell out whole values
// swiftlint:disable multiline_parameters - the model factory takes defaults one per line
import Foundation
import HermesCore
import Testing
@testable import Hermes

@MainActor
struct RoomViewModelTests {
    private typealias Fixture = RoomEventFixture

    private func makeModel(
        events: [RoomEvent] = [], driver: RoomDriverStatus? = nil, members: [String] = ["scout", "scribe"],
        onDisbanded: @escaping @MainActor () -> Void = {}
    ) -> (RoomViewModel, FakeRoomService, ManualSleeper) {
        let service = FakeRoomService()
        let room = Fixture.room("r1", members: members)
        service.seed(room, events: events, driver: driver)
        let sleeper = ManualSleeper()
        let model = RoomViewModel(room: room, service: service, sleep: sleeper.sleep, now: { testNow }, onDisbanded: onDisbanded)
        return (model, service, sleeper)
    }

    // MARK: Reading

    @Test func openReadsTheStateAndTheLogInOrder() async {
        let (model, service, _) = makeModel(events: [
            Fixture.userMessage("r1", seq: 1, text: "hello"),
            Fixture.memberMessage("r1", seq: 2, member: "scout", text: "hi there"),
        ])
        await model.open()
        #expect(model.loadState == .loaded)
        #expect(model.rows.count == 2)
        guard case .user = model.rows[0], case .member = model.rows[1] else { Issue.record("expected user then member"); return }
        #expect(service.read { $0.logRequests.map(\.since) } == [0])
    }

    @Test func aLongRoomOpensOnItsNewestEvents() async {
        let events = (1...500).map { Fixture.userMessage("r1", seq: $0, text: "m\($0)") }
        let (model, service, _) = makeModel(events: events)
        await model.open()
        #expect(service.read { $0.logRequests.map(\.since) } == [500 - RoomViewModel.initialWindow])
        #expect(model.rows.count == RoomViewModel.initialWindow)
    }

    @Test func laterPollsReadOnlyWhatFollowsTheLastSeqAndSkipTheLogWhenItDidNotGrow() async {
        let (model, service, _) = makeModel(events: [Fixture.userMessage("r1", seq: 1, text: "hello")])
        await model.open()
        await model.refreshNow()
        #expect(service.count("log") == 1)
        service.append(Fixture.memberMessage("r1", seq: 2, member: "scout", text: "hi"))
        await model.refreshNow()
        #expect(service.read { $0.logRequests.map(\.since) } == [0, 1])
        #expect(model.rows.count == 2)
    }

    @Test func aRoomThatIsGoneEndsPollingAndTellsTheOwnerOnce() async {
        var told = 0
        let (model, service, _) = makeModel(onDisbanded: { told += 1 })
        await model.open()
        service.update { $0.rooms.removeAll() }
        await model.refreshNow()
        await model.refreshNow()
        #expect(model.isGone)
        #expect(told == 1)
        #expect(model.headerState(connection: nil) == .disbanded)
    }

    // MARK: Cadence

    @Test func pollsQuicklyWhileMembersWorkSlowlyOtherwiseAndBacksOffOnFailure() async {
        let (model, service, _) = makeModel(events: [Fixture.userMessage("r1", seq: 1, text: "x")])
        await model.open()
        #expect(model.nextDelay == RoomViewModel.idleInterval)
        service.update { $0.drivers["r1"] = RoomDriverStatus(working: true, memberActivity: [RoomMemberActivity(memberID: "scout", status: .running)]) }
        await model.refreshNow()
        #expect(model.nextDelay == RoomViewModel.busyInterval)
        service.update { $0.errors["state"] = GatewayError.timeout(method: "groups.state") }
        await model.refreshNow()
        #expect(model.nextDelay == .seconds(4))
        await model.refreshNow()
        #expect(model.nextDelay == .seconds(8))
        service.update { $0.errors["state"] = nil }
        await model.refreshNow()
        #expect(model.nextDelay == RoomViewModel.busyInterval)
    }

    @Test func startSleepsBetweenPollsAndStopCancelsTheLoop() async {
        let (model, service, sleeper) = makeModel(events: [Fixture.userMessage("r1", seq: 1, text: "x")])
        model.start()
        #expect(await eventually { sleeper.pendingCount == 1 })
        service.append(Fixture.memberMessage("r1", seq: 2, member: "scout", text: "late"))
        sleeper.releaseAll()
        #expect(await eventually { model.rows.count == 2 })
        model.stop()
        #expect(await eventually { sleeper.pendingCount == 0 })
    }

    // MARK: Sending

    @Test func aSentMessageShowsAtOnceThenSettlesIntoTheLogUnderTheIdOfItsOwn() async throws {
        let (model, service, _) = makeModel()
        await model.open()
        let gate = AsyncGate()
        service.update { $0.sendGate = gate }
        model.draft = "@scout hello"
        let sending = Task { await model.send() }
        #expect(await eventually { gate.waiterCount == 1 })
        #expect(model.draft.isEmpty)
        guard case let .pending(message) = try #require(model.rows.last) else { Issue.record("expected a pending row"); return }
        #expect(message.phase == .sending && message.text == "@scout hello")
        #expect(message.threadID == message.id)
        gate.open()
        await sending.value
        #expect(model.pending.isEmpty)
        guard case let .user(logged) = try #require(model.rows.last) else { Issue.record("expected the logged message"); return }
        #expect(logged.eventID == RoomEvent.loggedUserEventID(forClientID: message.id))
        #expect(service.read { $0.sent.count } == 1)
    }

    @Test func aFailedSendCanBeSentAgainWithTheSameIdAndPostsOnce() async throws {
        let (model, service, _) = makeModel()
        await model.open()
        service.update { $0.onceErrors["send"] = GatewayError.rpc(code: 5112, message: "worker unavailable") }
        model.draft = "hello"
        await model.send()
        let failed = try #require(model.pending.first)
        #expect(failed.phase == .failed("worker unavailable"))
        await model.resend(failed.id)
        await model.resend(failed.id)
        #expect(model.pending.isEmpty)
        #expect(service.read { $0.sent.map(\.eventID) }.allSatisfy { $0 == failed.id })
        #expect(model.rows.filter { if case .user = $0 { true } else { false } }.count == 1)
    }

    @Test func aTimeoutLeavesTheMessageUncertainAndDiscardingGivesTheTextBack() async throws {
        let (model, service, _) = makeModel()
        await model.open()
        service.update { $0.onceErrors["send"] = GatewayError.timeout(method: "groups.send") }
        model.draft = "maybe sent"
        await model.send()
        let message = try #require(model.pending.first)
        #expect(message.phase == .uncertain)
        model.discard(message.id)
        #expect(model.pending.isEmpty && model.draft == "maybe sent")
    }

    @Test func aReplyInAThreadContinuesItsTopic() async {
        let (model, service, _) = makeModel(events: [Fixture.userMessage("r1", seq: 1, text: "topic", thread: "topic-1")])
        await model.open()
        model.replyInThread("topic-1", excerpt: "topic")
        model.draft = "more"
        await model.send()
        #expect(service.read { $0.sent.first?.threadID } == "topic-1")
        #expect(model.replyTarget == nil)
    }

    @Test func aSendToARoomThatIsGoneMarksItGone() async {
        let (model, service, _) = makeModel()
        await model.open()
        service.update { $0.errors["send"] = GatewayError.rpc(code: 4111, message: "hosted room not found") }
        model.draft = "hi"
        await model.send()
        #expect(model.isGone && model.pending.isEmpty)
    }

    // MARK: Mentions

    @Test func theComposerCompletesMentionsAndNamesTheAudience() {
        let (model, _, _) = makeModel()
        model.draft = "hello @sc"
        #expect(model.mentionSuggestions.map(\.handle) == ["scout", "scribe"])
        model.insertMention(model.members[0])
        #expect(model.draft == "hello @scout ")
        #expect(model.audienceDescription == "@scout")
        model.draft = "hello"
        #expect(model.audienceDescription == "Everyone")
        model.draft = ""
        model.replyTo(model.members[1])
        #expect(model.draft == "@scribe ")
    }

    // MARK: Work

    @Test func stopCancelsTheWorkAndOnlyOffersItWhileMembersWork() async {
        let (model, service, _) = makeModel(
            events: [Fixture.userMessage("r1", seq: 1, text: "go")],
            driver: RoomDriverStatus(working: true, memberActivity: [RoomMemberActivity(memberID: "scout", status: .running, tool: "terminal")])
        )
        await model.open()
        #expect(model.canStop)
        #expect(model.memberStatuses[0].kind == .working(tool: "terminal", since: nil))
        #expect(model.headerState(connection: nil) == .working(since: nil))
        await model.stopWork()
        #expect(service.count("stop") == 1)
        #expect(!model.canStop && !model.isBusy)
    }

    @Test func aPausedDiscussionContinuesOnce() async {
        let (model, service, _) = makeModel(events: [
            Fixture.userMessage("r1", seq: 1, text: "go", id: "user:1"),
            Fixture.memberMessage("r1", seq: 2, member: "scout", text: "a"),
            Fixture.activity("r1", seq: 3, status: "bounded", reason: "max_messages"),
        ])
        await model.open()
        #expect(model.pause?.discussionEventID == "user:1")
        #expect(model.text(for: RoomNotice(eventID: "x", seq: 0, kind: .paused(reasonCode: "max_messages"), date: nil)).hasPrefix("Paused"))
        await model.continueDiscussion()
        #expect(service.read(\.continued) == ["user:1"])
        #expect(model.pause == nil)
    }

    @Test func approvingAnswersTheExactRequestAndClearsTheCard() async throws {
        let action = Fixture.approval(member: "scout")
        let (model, service, _) = makeModel(
            events: [Fixture.userMessage("r1", seq: 1, text: "run")], driver: RoomDriverStatus(working: true, pendingActions: [action])
        )
        await model.open()
        #expect(model.approvals == [action] && model.needsYou)
        await model.answer(action, choice: .once)
        #expect(service.read { $0.answers.map(\.choice) } == [.once])
        #expect(model.approvals.isEmpty)
    }

    @Test func anApprovalWithNothingToReviewCanOnlyBeDenied() async {
        var action = Fixture.approval(member: "scout", command: "")
        action.approval?.description = "does things"
        let (model, service, _) = makeModel(
            events: [Fixture.userMessage("r1", seq: 1, text: "run")], driver: RoomDriverStatus(working: true, pendingActions: [action])
        )
        await model.open()
        await model.answer(action, choice: .once)
        #expect(service.count("approve") == 0)
        await model.answer(action, choice: .deny)
        #expect(service.count("approve") == 1)
    }

    @Test func anApprovalSomeoneElseSettledIsNotAnErrorToast() async {
        let action = Fixture.approval(member: "scout")
        let (model, service, _) = makeModel(driver: RoomDriverStatus(working: true, pendingActions: [action]))
        await model.open()
        service.update { $0.errors["approve"] = GatewayError.rpc(code: 5119, message: "room approval is no longer pending") }
        await model.answer(action, choice: .deny)
        #expect(model.toast == nil)
    }

    @Test func aFailedMemberShowsInItsStatusAndTheNotice() async throws {
        let (model, _, _) = makeModel(events: [
            Fixture.userMessage("r1", seq: 1, text: "go", id: "user:1"),
            Fixture.failure("r1", seq: 2, member: "scribe", error: "HTTP 401: bad key\nmore"),
        ])
        await model.open()
        #expect(model.memberStatuses[1].kind == .failed("HTTP 401: bad key"))
        guard case let .notice(notice) = try #require(model.rows.last) else { Issue.record("expected a notice"); return }
        #expect(model.text(for: notice) == "scribe couldn't answer: HTTP 401: bad key")
        #expect(model.isProblem(notice))
    }

    @Test func aMemberAskingTheUserShowsInTheHeader() async {
        let (model, _, _) = makeModel(events: [
            Fixture.userMessage("r1", seq: 1, text: "plan"),
            Fixture.memberMessage("r1", seq: 2, member: "scout", text: "Which day, @user?"),
        ])
        await model.open()
        #expect(model.askingMember?.memberID == "scout")
        #expect(model.headerState(connection: nil) == .waiting)
        #expect(model.headerState(connection: .waitingForNetwork) == .offline)
    }

    // MARK: Administration

    @Test func renameTrimsAndSkipsNoOps() async {
        let (model, service, _) = makeModel()
        await model.open()
        #expect(await model.rename(to: "  Roadmap  "))
        #expect(model.title == "Roadmap")
        #expect(!(await model.rename(to: "Roadmap")))
        #expect(!(await model.rename(to: "   ")))
        #expect(service.count("rename") == 1)
    }

    @Test func contextIsValidatedBeforeItIsSent() async {
        let (model, service, _) = makeModel()
        await model.open()
        let tooLong = RoomContext(notes: String(repeating: "x", count: RoomContext.maxNotesBytes + 1))
        #expect(!(await model.saveContext(tooLong)))
        #expect(model.toast != nil)
        #expect(!(await model.saveContext(RoomContext(routing: .lead))))
        #expect(service.count("context") == 0)
        #expect(await model.saveContext(RoomContext(purpose: " Plan ", notes: "n", routing: .lead, leadMemberID: "scout")))
        #expect(model.context == RoomContext(purpose: "Plan", notes: "n", routing: .lead, leadMemberID: "scout"))
    }

    @Test func disbandingTellsTheOwnerAndEndsTheRoom() async {
        var told = 0
        let (model, service, _) = makeModel(onDisbanded: { told += 1 })
        await model.open()
        #expect(await model.disband())
        #expect(model.isGone && told == 1)
        #expect(service.count("disband") == 1)
    }
}
// swiftlint:enable multiline_parameters
// swiftlint:enable line_length
