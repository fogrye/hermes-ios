// swiftlint:disable line_length - fixtures and scripted fakes spell out whole values
import Foundation
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A group chat's transcript is the chat's collection view: a send follows the typing rows and stops at the top of the first
/// reply, a reader who scrolls away is left alone, the jump button brings the end back, with the keyboard up and down. The
/// rule itself is `ChatFollowRule`; these tests drive it through a real `RoomViewModel` (a fake gateway, rows from its log)
/// into a hosted `TranscriptViewController`.
@MainActor
@Suite("Group chat transcript", .serialized)
struct RoomTranscriptTests {
    private typealias Fixture = RoomEventFixture

    nonisolated private static let topInset: CGFloat = 116
    nonisolated static let composerInset: CGFloat = 134
    /// The composer plus the software keyboard.
    nonisolated static let keyboardInset: CGFloat = 134 + 336

    private static func text(_ tag: String, paragraphs: Int) -> String {
        (1...paragraphs).map {
            "\(tag) paragraph \($0). A deliberately long sentence so the message needs many lines of text on a phone screen."
        }.joined(separator: "\n\n")
    }

    @MainActor
    private final class Host {
        let service = FakeRoomService()
        let model: RoomViewModel
        let state = TranscriptScrollState()
        let controller: TranscriptViewController
        let window: UIWindow
        var input: TranscriptInput
        let context: RoomCellContext

        /// A room whose log holds `history` exchanges (a message of the user and a four-paragraph answer each).
        init(history: Int = 30, bottomInset: CGFloat = RoomTranscriptTests.composerInset) throws {
            var events: [RoomEvent] = []
            for index in 0..<history {
                events.append(Fixture.userMessage("r1", seq: 2 * index + 1, text: "Question \(index)"))
                events.append(Fixture.memberMessage(
                    "r1", seq: 2 * index + 2, member: "scout", text: RoomTranscriptTests.text("Old \(index)", paragraphs: 4)
                ))
            }
            let room = Fixture.room("r1", members: ["scout", "scribe"])
            service.seed(room, events: events)
            model = RoomViewModel(room: room, service: service, sleep: ManualSleeper().sleep, now: { testNow })
            controller = TranscriptViewController(state: state, actions: nil, pixel: 1.0 / 3)
            context = RoomCellContext(resolver: model.resolver, actions: RoomCellActions())
            input = TranscriptInput(
                items: [], hasEarlier: false, sendCount: 0, sendKind: .message, replyStartID: nil, newestRequestRowID: nil,
                sideCardCount: 0, jump: nil,
                insets: UIEdgeInsets(top: RoomTranscriptTests.topInset, left: 0, bottom: bottomInset, right: 0),
                environment: TranscriptEnvironment(
                    openURL: OpenURLAction { _ in .discarded }, showToast: ShowToastAction(), markdownMedia: nil,
                    markdownFiles: nil, chatFiles: nil, canvasResolver: nil
                )
            )
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        }

        /// Reads the room and shows it (what the screen does on its first frame).
        func open() async {
            await model.open()
            push()
            window.rootViewController = controller
            window.makeKeyAndVisible()
        }

        /// What the screen hands the collection after the model changed.
        func push() {
            input.items = model.transcriptItems(context: context)
            input.sendCount = model.sendCount
            input.replyStartID = model.replyStartID
            controller.update(input, actions: nil, toggleTurn: { _ in })
        }

        var collection: UICollectionView { controller.collectionView }

        /// How far content still extends below the visible bottom edge.
        var distance: CGFloat {
            collection.contentSize.height + collection.adjustedContentInset.bottom
                - (collection.contentOffset.y + collection.bounds.height)
        }

        /// The top of the item `id` on screen, relative to the top of the visible area.
        func top(of id: String) -> CGFloat? {
            guard let frame = controller.layout.frame(of: id) else { return nil }
            return frame.minY + Theme.Spacing.l - collection.contentOffset.y - collection.adjustedContentInset.top
        }

        /// The finger drags the content by `delta` (positive reveals later content) and lets go.
        func drag(by delta: CGFloat) {
            let view = controller.collectionView!
            view.forcedDragging = true
            controller.scrollViewWillBeginDragging(view)
            view.contentOffset.y += delta
            view.forcedDragging = false
            controller.scrollViewDidEndDragging(view, willDecelerate: false)
        }

        /// The user types and sends; the message is on its way (unconfirmed) on the screen.
        func send(_ text: String) throws -> String {
            model.draft = text
            let id = try #require(model.queueDraft())
            push()
            return id
        }

        /// The members at work (their typing rows) or none.
        func work(_ members: [String]) async {
            let activity = members.map { RoomMemberActivity(memberID: $0, status: .running, startedAt: testNow) }
            service.update { $0.drivers["r1"] = RoomDriverStatus(working: !members.isEmpty, memberActivity: activity) }
            await model.refreshNow()
            push()
        }

        /// A member's message reaches the log; the poll picks it up.
        @discardableResult
        func reply(from member: String, _ text: String, working: [String] = []) async -> String {
            let seq = (service.read { $0.events["r1"]?.last?.seq } ?? 0) + 1
            service.append(Fixture.memberMessage("r1", seq: seq, member: member, text: text))
            let activity = working.map { RoomMemberActivity(memberID: $0, status: .running, startedAt: testNow) }
            service.update { $0.drivers["r1"] = RoomDriverStatus(working: !working.isEmpty, memberActivity: activity) }
            await model.refreshNow()
            push()
            return "m:\(seq)"
        }

        func settle(timeout: Duration = .seconds(5)) async {
            let deadline = ContinuousClock.now + timeout
            var last: (CGFloat, CGFloat)?
            var stableTicks = 0
            while ContinuousClock.now < deadline, stableTicks < 3 {
                try? await Task.sleep(for: .milliseconds(30))
                window.layoutIfNeeded()
                let now = (collection.contentSize.height, collection.contentOffset.y)
                stableTicks = last.map { $0 == now } == true ? stableTicks + 1 : 0
                last = now
            }
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    // MARK: Rows and items

    @Test("a reply start is the first member message after the user's newest message, sent or on its way")
    func replyStart() {
        let user = RoomRow.user(RoomUserMessage(eventID: "u1", seq: 1, threadID: "t", text: "hi", date: nil))
        let other = RoomRow.member(RoomMemberMessage(eventID: "m1", seq: 2, memberID: "scout", threadID: nil, text: "a", date: nil))
        let later = RoomRow.member(RoomMemberMessage(eventID: "m2", seq: 3, memberID: "scribe", threadID: nil, text: "b", date: nil))
        let notice = RoomRow.notice(RoomNotice(eventID: "n1", seq: 4, kind: .paused(reasonCode: "max"), date: nil))
        let pending = RoomRow.pending(PendingRoomMessage(id: "p1", threadID: "p1", text: "again", files: [], phase: .sending))
        #expect([RoomRow]().newestReplyStartID == nil)
        #expect([user].newestReplyStartID == nil, "no member has answered yet")
        #expect([other].newestReplyStartID == nil, "a member's message with no message of the user before it")
        #expect([user, other, later].newestReplyStartID == "m1", "the first of several members answering")
        #expect([user, notice, other, later].newestReplyStartID == "m1", "a system row in between is not a reply")
        #expect([user, other, later, pending].newestReplyStartID == nil, "the last turn's replies are the old ones once a message is on its way")
    }

    @Test("the items are the welcome of an empty room, the rows, then approvals, retries, the pause and the typing rows, spaced like the rows of old")
    func items() async throws {
        let host = try Host(history: 0)
        #expect(host.model.transcriptItems(context: host.context).map(\.id) == ["room.welcome"], "an unloaded empty room draws its welcome")
        await host.model.open()
        #expect(host.model.transcriptItems(context: host.context).map(\.id) == ["room.welcome"])

        host.service.append(Fixture.userMessage("r1", seq: 1, text: "hello"))
        host.service.append(Fixture.memberMessage("r1", seq: 2, member: "scout", text: "hi"))
        let approval = Fixture.approval(member: "scout")
        let retry = RoomPendingAction(kind: .retry, memberID: "scribe", taskID: "dtask:scribe", executionGeneration: 1)
        host.service.update {
            $0.drivers["r1"] = RoomDriverStatus(
                working: true, pendingActions: [approval, retry],
                memberActivity: [RoomMemberActivity(memberID: "scribe", status: .running, startedAt: testNow)]
            )
        }
        await host.model.refreshNow()
        let items = host.model.transcriptItems(context: host.context)
        #expect(items.map(\.id) == ["user:1", "m:2", "approval:" + approval.id, "retry:" + retry.id, "typing:scribe"])
        #expect(items.map(\.gap) == [0] + Array(repeating: Theme.Spacing.l, count: 4), "the first row has nothing above it")
        #expect(Set(items.map(\.id)).count == items.count)
        #expect(host.model.replyStartID == "m:2")
    }

    @Test("a message the user sends bumps the send count once: the composer and the share hand-off both go through it; sending it again does not")
    func sendCounts() async throws {
        let host = try Host(history: 1)
        await host.model.open()
        #expect(host.model.sendCount == 0)
        host.model.draft = "first"
        let id = try #require(host.model.queueDraft())
        #expect(host.model.sendCount == 1)
        host.service.update { $0.errors["send"] = GatewayError.timeout(method: "groups.send") }
        await host.model.deliver(id)
        host.service.update { $0.errors["send"] = nil }
        await host.model.resend(id)
        #expect(host.model.sendCount == 1, "a resend is the same message")
        host.model.draft = "second"
        _ = host.model.queueDraft()
        #expect(host.model.sendCount == 2)
        host.model.draft = "  "
        #expect(host.model.queueDraft() == nil)
        #expect(host.model.sendCount == 2, "nothing was sent")
    }

    @Test("the poll shows what the members do and what they wrote in one step, never one before the other")
    func pollLandsTogether() async throws {
        let host = try Host(history: 1)
        await host.work(["scout"])
        #expect(host.model.workingMembers.map(\.id) == ["scout"])
        let gate = AsyncGate()
        host.service.update { $0.logGate = gate }
        let seq = (host.service.read { $0.events["r1"]?.last?.seq } ?? 0) + 1
        host.service.append(Fixture.memberMessage("r1", seq: seq, member: "scout", text: "done"))
        host.service.update { $0.drivers["r1"] = RoomDriverStatus(working: false, memberActivity: []) }
        let polling = Task { await host.model.refreshNow() }
        #expect(await eventually { gate.waiterCount == 1 })
        #expect(host.model.workingMembers.map(\.id) == ["scout"], "the typing row left before the message arrived")
        #expect(host.model.rows.count == 2)
        gate.open()
        await polling.value
        #expect(host.model.workingMembers.isEmpty)
        #expect(host.model.rows.count == 3)
    }

    // MARK: Following

    @Test("a send follows the message and the typing rows, then stops when the first reply's top reaches the top, with the keyboard down and up", arguments: [Self.composerInset, Self.keyboardInset])
    func sendFollowsThenLandsTheReply(bottomInset: CGFloat) async throws {
        let host = try Host(bottomInset: bottomInset)
        await host.open()
        await host.settle()
        #expect(abs(host.distance) < 1, "the room opens at its end")
        #expect(host.state.isFollowing && !host.state.hasContentBelow)

        let id = try host.send("tall please")
        await host.settle()
        #expect(host.state.isFollowing, "a send follows the end")
        #expect(abs(host.distance) < 1, "the message is right above the composer")

        await host.model.deliver(id)
        host.push()
        await host.settle()
        #expect(abs(host.distance) < 1)

        await host.work(["scout", "scribe"])
        await host.settle()
        #expect(host.state.isFollowing, "the typing rows are followed")
        #expect(abs(host.distance) < 1)

        // A tall reply arrives whole in one poll: its top, not its end, is where the view stops.
        let reply = await host.reply(from: "scout", Self.text("Reply", paragraphs: 28), working: ["scribe"])
        await host.settle()
        let top = try #require(host.top(of: reply))
        #expect(top >= 0 && top < 20, "the reply landed at y=\(top) below the top of the visible area")
        #expect(!host.state.isFollowing, "the follow ended at the reply")
        #expect(host.state.hasContentBelow, "the jump button appears when the reply stops")

        // From there nothing moves the view: the second member's reply arrives below.
        let offset = host.collection.contentOffset.y
        await host.reply(from: "scribe", Self.text("Second", paragraphs: 6))
        await host.settle()
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "the second reply moved the view")
        host.close()
    }

    @Test("with replies in chunks the first one lands at the top: a short first reply is followed, a tall second one does not take the stop", arguments: [Self.composerInset, Self.keyboardInset])
    func chunkedRepliesStopAtTheFirst(bottomInset: CGFloat) async throws {
        let host = try Host(bottomInset: bottomInset)
        await host.open()
        await host.settle()
        let id = try host.send("hello everyone")
        await host.model.deliver(id)
        host.push()
        await host.work(["scout", "scribe"])
        await host.settle()

        // The first poll brings a short reply: it is far from the top, the end is still followed.
        let first = await host.reply(from: "scout", "Short answer.", working: ["scribe"])
        await host.settle()
        #expect(host.state.isFollowing, "a short reply does not end the follow")
        #expect(abs(host.distance) < 1)
        let firstTop = try #require(host.top(of: first))
        #expect(firstTop > 100, "the short reply is near the bottom, at y=\(firstTop)")

        // The next poll brings a tall one: the view goes down to the FIRST reply's top and stops there.
        await host.reply(from: "scribe", Self.text("Second", paragraphs: 28))
        await host.settle()
        let landed = try #require(host.top(of: first))
        #expect(landed >= 0 && landed < 20, "the first reply is at y=\(landed), not at the top")
        #expect(!host.state.isFollowing)
        #expect(host.state.hasContentBelow)
        host.close()
    }

    @Test("a reader who scrolls away is left alone, the jump button brings the end back and follows it, a send from anywhere jumps to the end")
    func readerAndJumpButton() async throws {
        let host = try Host()
        await host.open()
        await host.settle()
        host.drag(by: -2000)
        #expect(!host.state.isFollowing, "scrolling up stops following at once")
        await host.settle()
        #expect(host.state.hasContentBelow, "the jump button shows")
        let offset = host.collection.contentOffset.y
        await host.reply(from: "scout", "Something new")
        await host.settle()
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "a message below moved a reader who scrolled up")

        host.state.jumpToBottom()
        await host.settle()
        #expect(host.state.isFollowing, "the button follows the end again")
        #expect(abs(host.distance) < 1)
        #expect(!host.state.hasContentBelow, "the button is gone with it")

        host.drag(by: -2000)
        await host.settle()
        let id = try host.send("hello from far away")
        await host.settle()
        #expect(host.state.isFollowing, "a send jumps to the end from wherever the reader is")
        #expect(abs(host.distance) < 1)
        await host.model.deliver(id)
        host.close()
    }

    // MARK: Lifetime

    /// The group chat's transcript is the same controller: a drag toward older messages puts the keyboard away after
    /// `ChatKeyboardRule.dismissDistance`, not before (`TranscriptKeyboardTests` covers the rule and the controller).
    @Test("a drag toward older messages puts the group chat's keyboard away after the distance")
    func dragPutsTheKeyboardAway() async throws {
        let host = try Host()
        await host.open()
        await host.settle()
        let field = ComposerTextView()
        field.text = "a draft"
        field.frame = CGRect(x: 0, y: 700, width: 300, height: 40)
        host.window.addSubview(field)
        #expect(field.becomeFirstResponder())

        let view = host.controller.collectionView!
        view.forcedDragging = true
        view.forcedTranslation = 0
        host.controller.scrollViewWillBeginDragging(view)
        for _ in 0..<5 {
            view.forcedTranslation = (view.forcedTranslation ?? 0) + 5
            view.contentOffset.y -= 5
        }
        #expect(field.isFirstResponder, "25 pt is short of the distance")
        for _ in 0..<2 {
            view.forcedTranslation = (view.forcedTranslation ?? 0) + 5
            view.contentOffset.y -= 5
        }
        #expect(!field.isFirstResponder, "35 pt of finger toward older messages")
        #expect(field.text == "a draft")
        view.forcedDragging = false
        view.forcedTranslation = nil
        host.controller.scrollViewDidEndDragging(view, willDecelerate: false)
        host.window.isHidden = true
    }

    /// The transcript keeps the actions and the environment it was given in its cells; a popped screen must still free the
    /// model they reach (the closures hold it weakly).
    @Test("the room's cells do not keep the model alive")
    func cellsDoNotRetainTheModel() async throws {
        weak var weakModel: RoomViewModel?
        var window: UIWindow?
        do {
            let service = FakeRoomService()
            let room = Fixture.room("r1")
            service.seed(room, events: [
                Fixture.userMessage("r1", seq: 1, text: "hello"), Fixture.memberMessage("r1", seq: 2, member: "scout", text: "hi"),
            ])
            let model = RoomViewModel(room: room, service: service, sleep: ManualSleeper().sleep, now: { testNow })
            await model.open()
            weakModel = model
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window?.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window?.rootViewController = UIHostingController(rootView: RoomTranscriptView(model: model))
            window?.makeKeyAndVisible()
            #expect(
                await eventually(timeout: .seconds(20)) { Self.collection(in: window)?.visibleCells.isEmpty == false },
                "the transcript never showed a cell"
            )
        }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        #expect(await eventually { weakModel == nil }, "the view model outlived a transcript that showed it")
    }

    private static func collection(in window: UIWindow?) -> UICollectionView? {
        func find(_ view: UIView) -> UICollectionView? {
            if let collection = view as? TranscriptCollectionView { return collection }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return window.flatMap(find)
    }
}
// swiftlint:enable line_length
