import Foundation
import HermesCore
import HermesShare
import Testing
import UIKit
@testable import Hermes

/// What `MainTabView` does with a share the extension left in the App Group: `ShareInbox.claim` → `shareOpening` →
/// `register` → the screen's view model starts with the text in its composer and the files loading as attachments (a
/// chat's, a Bot Chat's or a group chat's): the model of the screen that is made for it, or the one that is already open.
@MainActor
@Suite("Share hand-off")
struct ShareHandOffTests {
    @MainActor
    private final class Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-handoff-\(UUID().uuidString)", isDirectory: true)
        let store: ShareImportStore
        let session: AppSession
        let gateway = FakeGateway()
        let rooms = FakeRoomService()

        init(bots: [BotProfile] = []) {
            let container = ShareContainer(root: root)
            store = ShareImportStore(container: container)
            gateway.update { $0.bots = bots }
            session = AppSession(
                account: FakeAuth.account, dashboard: FakeDashboard(), gateway: gateway, cron: FakeCron(), memory: FakeMemory(),
                projects: FakeProjects(), preferences: Preferences(defaults: TestDefaults.make()),
                media: MediaFactory(
                    makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { _, _, _ in FakeTranscriber(result: .success("")) }
                ),
                defaults: TestDefaults.make(), shareContainer: container, roomService: rooms, sleep: noSleep, signOut: {}
            )
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        /// What the extension does: files first, the manifest last. A name ending in `.png` is a real (small, opaque) picture.
        func stage(
            destination: ShareDestination, text: String, files: [String] = ["Report.pdf"], autoSend: Bool = false
        ) throws -> ShareImport {
            let id = UUID().uuidString
            let directory = try store.beginStaging(id: id)
            var attachments: [ShareAttachment] = []
            for (index, name) in files.enumerated() {
                let folder = directory.appendingPathComponent("\(index + 1)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let isPicture = name.hasSuffix(".png")
                let data = isPicture ? Self.pictureData() : Data("%PDF-1.4".utf8)
                try data.write(to: folder.appendingPathComponent(name))
                attachments.append(ShareAttachment(
                    filename: name, storedName: "\(index + 1)/\(name)", typeIdentifier: isPicture ? "public.png" : "com.adobe.pdf",
                    size: data.count, isImage: isPicture
                ))
            }
            let manifest = ShareImport(id: id, destination: destination, text: text, attachments: attachments, autoSend: autoSend)
            try store.commit(manifest)
            return manifest
        }

        private static func pictureData() -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let side: CGFloat = 16
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { context in
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            }
        }

        /// What `MainTabView.openShare` does before it pushes the screen.
        func open(_ item: ShareImport) async throws -> (share: ClaimedShare, opening: ShareOpening) {
            let share = try #require(await session.shareInbox.claim(id: item.id))
            let opening = await session.shareOpening(for: share.manifest.destination)
            session.shareInbox.register(share, for: opening)
            return (share, opening)
        }

        func roomModel(_ room: HostedRoom) throws -> RoomViewModel {
            let environment = try #require(session.roomsEnvironment)
            return session.makeRoomViewModel(for: RoomRoute(room: room), in: environment)
        }
    }

    @Test("a share opens a new chat with its agent: the text is in the composer at once, the file loads, the staged copy goes")
    func newChat() async throws {
        let rig = Rig()
        let item = try rig.stage(destination: ShareDestination(profile: "ops"), text: "Look at this")

        let share = try #require(await rig.session.shareInbox.claim(id: item.id))
        #expect(share.manifest.id == item.id && share.manifest.text == item.text && share.manifest.attachments == item.attachments)
        #expect(rig.store.pending().isEmpty, "claiming takes the share out of the waiting ones")
        #expect(await rig.session.shareInbox.claim(id: item.id) == nil, "a share is claimed once")

        let opening = await rig.session.shareOpening(for: share.manifest.destination)
        guard case let .chat(target) = opening, case let .newChat(profile, instance, _) = target else {
            Issue.record("a share for a new chat opened \(opening)")
            return
        }
        #expect(profile == "ops")
        #expect(instance >= 1_000_000, "a share's chat never equals one that /new counts up to")
        rig.session.shareInbox.register(share, for: opening)

        let model = rig.session.makeChatViewModel(for: target)
        #expect(model.composer.draft == "Look at this", "the text is there in the chat's first frame")
        #expect(await eventually { model.composer.attachments.map(\.filename) == ["Report.pdf"] })
        #expect(
            await eventually { !FileManager.default.fileExists(atPath: share.directory.path) },
            "the staged files go once they are loaded"
        )

        let again = rig.session.makeChatViewModel(for: target)
        #expect(again.composer.draft.isEmpty && again.composer.attachments.isEmpty, "the chat takes the share once")
    }

    @Test("a share for an existing chat opens that chat, and another chat of the same agent gets nothing")
    func existingChat() async throws {
        let rig = Rig()
        let item = try rig.stage(
            destination: ShareDestination(profile: "ops", sessionID: "s1"), text: "Also this", files: ["a.pdf", "b.pdf"]
        )
        let share = try #require(await rig.session.shareInbox.claim(id: nil), "no id: the oldest waiting share")
        #expect(share.manifest.id == item.id)

        let opening = await rig.session.shareOpening(for: share.manifest.destination)
        guard case let .chat(target) = opening else {
            Issue.record("a share for an existing chat opened \(opening)")
            return
        }
        #expect(target.storedID == "s1")
        rig.session.shareInbox.register(share, for: opening)

        let other = rig.session.makeChatViewModel(for: .newChat(profile: "ops", instance: 1))
        #expect(other.composer.draft.isEmpty, "only the chat the share was registered for takes it")

        let model = rig.session.makeChatViewModel(for: target)
        #expect(model.composer.draft == "Also this")
        #expect(
            await eventually { model.composer.attachments.map(\.filename) == ["a.pdf", "b.pdf"] },
            "the files become chips in the order they were shared"
        )
    }

    // MARK: Bot Chats

    @Test("a share for a Bot Chat opens that agent's Bot Chat: text in the composer, the file loading, no other bot's chat touched")
    func botChat() async throws {
        let ops = BotProfile(name: "ops")
        let rig = Rig(bots: [BotProfile(name: "default", isDefault: true), ops, BotProfile(name: "scout")])
        let item = try rig.stage(destination: ShareDestination(profile: "ops", botChat: true), text: "Look at this")

        let (share, opening) = try await rig.open(item)
        guard case let .botChat(target) = opening, case let .bot(bot) = target else {
            Issue.record("a share for a Bot Chat opened \(opening)")
            return
        }
        #expect(bot.name == "ops", "the roster was loaded to find the agent")

        let scout = rig.session.makeChatViewModel(for: .bot(BotProfile(name: "scout")))
        #expect(scout.composer.draft.isEmpty, "only the Bot Chat the share was registered for takes it")

        let model = rig.session.makeChatViewModel(for: target)
        #expect(model.composer.draft == "Look at this")
        #expect(await eventually { model.composer.attachments.map(\.filename) == ["Report.pdf"] })
        #expect(await eventually { !FileManager.default.fileExists(atPath: share.directory.path) })
        #expect(rig.session.makeChatViewModel(for: target).composer.draft.isEmpty, "the chat takes the share once")
    }

    @Test("the default agent's Bot Chat is the share with no profile")
    func defaultBotChat() async throws {
        let rig = Rig(bots: [BotProfile(name: "default", isDefault: true), BotProfile(name: "ops")])
        let item = try rig.stage(destination: ShareDestination(botChat: true), text: "Hi", files: [])

        let (_, opening) = try await rig.open(item)
        guard case let .botChat(.bot(bot)) = opening else {
            Issue.record("a share for the default Bot Chat opened \(opening)")
            return
        }
        #expect(bot.isDefault)
    }

    @Test("a Bot Chat whose agent is gone falls back to a new chat with the default agent, so nothing is lost")
    func botChatOfAnAgentThatIsGone() async throws {
        let rig = Rig(bots: [BotProfile(name: "default", isDefault: true)])
        let item = try rig.stage(destination: ShareDestination(profile: "deleted", botChat: true), text: "Keep this")

        let (_, opening) = try await rig.open(item)
        guard case let .chat(target) = opening, case let .newChat(profile, _, _) = target else {
            Issue.record("expected a new chat, got \(opening)")
            return
        }
        #expect(profile == nil)
        let model = rig.session.makeChatViewModel(for: target)
        #expect(model.composer.draft == "Keep this")
    }

    // MARK: Group chats

    @Test("a share for a group chat opens it with the text in its composer and the file loading; another room gets nothing")
    func groupChat() async throws {
        let rig = Rig()
        let room = RoomEventFixture.room("r1")
        rig.rooms.seed(room)
        rig.rooms.seed(RoomEventFixture.room("r2", name: "Other"))
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Look at this")

        let (share, opening) = try await rig.open(item)
        guard case let .room(opened) = opening else {
            Issue.record("a share for a group chat opened \(opening)")
            return
        }
        #expect(opened.roomID == "r1")

        let other = try rig.roomModel(RoomEventFixture.room("r2", name: "Other"))
        #expect(other.draft.isEmpty && other.attachments.isEmpty, "only the room the share was registered for takes it")

        let model = try rig.roomModel(opened)
        #expect(model.draft == "Look at this", "the text is there in the room's first frame")
        #expect(model.loadingAttachmentCount == 1, "so is the chip that stands for the file")
        #expect(await eventually { model.attachments.map(\.filename) == ["Report.pdf"] })
        #expect(await eventually { !FileManager.default.fileExists(atPath: share.directory.path) })
        #expect(rig.rooms.count("send") == 0, "Open in Hermes leaves it in the composer")

        let again = try rig.roomModel(opened)
        #expect(again.draft.isEmpty && again.attachments.isEmpty, "the room takes the share once")
    }

    @Test("Send for a group chat uploads the file and posts the message once the file is read")
    func groupChatAutoSend() async throws {
        let rig = Rig()
        let room = RoomEventFixture.room("r1")
        rig.rooms.seed(room)
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Look at this", autoSend: true)

        let (_, opening) = try await rig.open(item)
        guard case let .room(opened) = opening else {
            Issue.record("a share for a group chat opened \(opening)")
            return
        }
        let model = try rig.roomModel(opened)
        // The message, not the call: the fake notes a call when it starts, the message when it is committed, and that
        // is the moment everything the test reads about it exists.
        #expect(await eventually { rig.rooms.read(\.sent).count == 1 })

        let sent = try #require(rig.rooms.read(\.sent).first)
        #expect(sent.text == "Look at this" && sent.roomID == "r1")
        #expect(sent.attachments.map(\.name) == ["Report.pdf"] && sent.attachments.map(\.kind) == [.pdf])
        #expect(rig.rooms.read(\.uploads).map(\.name) == ["Report.pdf"])
        #expect(rig.rooms.read(\.uploads).first?.data == Data("%PDF-1.4".utf8))
        #expect(model.draft.isEmpty && model.attachments.isEmpty, "the composer is empty once the message is out")
    }

    @Test("Send for a group chat with text only posts the text")
    func groupChatAutoSendWithoutFiles() async throws {
        let rig = Rig()
        let room = RoomEventFixture.room("r1")
        rig.rooms.seed(room)
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Shared", files: [], autoSend: true)

        let (_, opening) = try await rig.open(item)
        guard case let .room(opened) = opening else {
            Issue.record("expected a room, got \(opening)")
            return
        }
        let model = try rig.roomModel(opened)
        #expect(await eventually { rig.rooms.read(\.sent).count == 1 }, "the message is committed, not just the call started")
        #expect(rig.rooms.read(\.sent).first?.text == "Shared")
        #expect(model.draft.isEmpty)
        #expect(model.sendCount == 1, "a share that is sent makes the transcript follow it like a typed message")
    }

    @Test("a photo sent into an empty group chat shows at once as the user's message with its chip, then settles into the log")
    func photoIntoAnEmptyGroupChat() async throws {
        let rig = Rig()
        let room = RoomEventFixture.room("r1")
        rig.rooms.seed(room)
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "", files: ["photo.png"], autoSend: true)
        let gate = AsyncGate()
        rig.rooms.update { $0.sendGate = gate }

        let (_, opening) = try await rig.open(item)
        guard case let .room(opened) = opening else {
            Issue.record("expected a room, got \(opening)")
            return
        }
        let model = try rig.roomModel(opened)
        #expect(await eventually { gate.waiterCount == 1 }, "the photo is uploaded and the post is on its way")

        #expect(rig.rooms.read(\.sent).isEmpty, "the log does not hold the message yet")
        guard case let .pending(message) = try #require(model.rows.last), model.rows.count == 1 else {
            Issue.record("expected the unconfirmed message to be the only row, got \(model.rows)")
            return
        }
        #expect(message.phase == .sending && message.text.isEmpty)
        #expect(message.files.map(\.filename) == ["photo.jpg"] && message.files.map(\.kind) == [.image])
        #expect(model.isBusy, "a message is on its way")

        gate.open()
        #expect(await eventually { model.pending.isEmpty && model.rows.count == 1 })
        guard case let .user(logged) = try #require(model.rows.last) else {
            Issue.record("expected the logged message, got \(model.rows)")
            return
        }
        #expect(logged.attachments.map(\.name) == ["photo.jpg"] && logged.attachments.map(\.kind) == [.image])
    }

    // MARK: A screen that is already open

    @Test("a share for the group chat that is open reaches that screen at once, and nothing is left for the next one")
    func groupChatAlreadyOpen() async throws {
        let rig = Rig()
        let room = RoomEventFixture.room("r1")
        rig.rooms.seed(room)
        let screen = try rig.roomModel(room)
        screen.draft = "half typed"
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Look at this")

        let (share, _) = try await rig.open(item)
        #expect(screen.draft == "half typed\n\nLook at this", "the text joins what was typed, in the same turn")
        #expect(screen.loadingAttachmentCount == 1, "so does the chip that stands for the file")
        #expect(await eventually { screen.attachments.map(\.filename) == ["Report.pdf"] })
        #expect(await eventually { !FileManager.default.fileExists(atPath: share.directory.path) })
        #expect(rig.rooms.count("send") == 0, "Open in Hermes leaves it in the composer")

        let later = try rig.roomModel(room)
        #expect(later.draft.isEmpty && later.attachments.isEmpty, "the share was not kept for a screen made later")
    }

    @Test("Send for the group chat that is open posts the share at once; what was typed or attached stays in the composer")
    func groupChatAlreadyOpenAutoSend() async throws {
        let rig = Rig()
        let room = RoomEventFixture.room("r1")
        rig.rooms.seed(room)
        let screen = try rig.roomModel(room)
        await screen.open()
        let own = PendingAttachment(kind: .file, data: Data("mine".utf8), filename: "mine.txt", mimeType: "text/plain")
        screen.draft = "half typed"
        screen.attachments = [own]
        screen.replyInThread("topic-1", excerpt: "an earlier topic")
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Look at this", autoSend: true)
        let gate = AsyncGate()
        rig.rooms.update { $0.sendGate = gate }

        _ = try await rig.open(item)
        #expect(await eventually { gate.waiterCount == 1 }, "the share is on its way")
        guard case let .pending(message) = try #require(screen.rows.last) else {
            Issue.record("expected the unconfirmed message, got \(screen.rows)")
            return
        }
        #expect(message.text == "Look at this" && message.files.map(\.filename) == ["Report.pdf"])
        #expect(message.threadID == message.id, "the share starts a topic of its own, it does not join the one being answered")
        #expect(screen.draft == "half typed" && screen.attachments.map(\.filename) == ["mine.txt"], "the composer is as the user left it")
        #expect(screen.replyTarget?.threadID == "topic-1")

        gate.open()
        #expect(await eventually { screen.pending.isEmpty })
        let sent = try #require(rig.rooms.read(\.sent).first)
        #expect(sent.text == "Look at this" && sent.attachments.map(\.name) == ["Report.pdf"], "the user's own file did not go along")
        #expect(rig.rooms.read(\.uploads).map(\.name) == ["Report.pdf"])
        #expect(screen.draft == "half typed" && screen.attachments.map(\.filename) == ["mine.txt"])
    }

    @Test("a share for another group chat does not reach the open one, and waits for its own screen")
    func anotherGroupChatIsNotTheOpenOne() async throws {
        let rig = Rig()
        let open = RoomEventFixture.room("r1")
        let other = RoomEventFixture.room("r2", name: "Other")
        rig.rooms.seed(open)
        rig.rooms.seed(other)
        let screen = try rig.roomModel(open)
        let item = try rig.stage(destination: ShareDestination(roomID: "r2"), text: "For the other one", files: [])

        _ = try await rig.open(item)
        #expect(screen.draft.isEmpty && screen.loadingAttachmentCount == 0, "the open screen shows another group chat")
        #expect(try rig.roomModel(other).draft == "For the other one")
    }

    @Test("a screen that is gone takes no share: the next screen for that group chat does")
    func aGoneScreenTakesNoShare() async throws {
        let rig = Rig()
        let room = RoomEventFixture.room("r1")
        rig.rooms.seed(room)
        weak var gone: RoomViewModel?
        do {
            let screen = try rig.roomModel(room)
            gone = screen
        }
        #expect(gone == nil, "nothing holds the model of a screen that was popped")
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Still here", files: [])

        _ = try await rig.open(item)
        #expect(try rig.roomModel(room).draft == "Still here")
    }

    @Test("a share for the existing chat that is open reaches its composer at once, and nothing is left for the next screen")
    func chatAlreadyOpen() async throws {
        let rig = Rig()
        let target = await rig.session.chatTarget(storedID: "s1", profile: "ops")
        let screen = rig.session.makeChatViewModel(for: target)
        screen.composer.draft = "half typed"
        let item = try rig.stage(destination: ShareDestination(profile: "ops", sessionID: "s1"), text: "Also this")

        let (share, opening) = try await rig.open(item)
        guard case let .chat(opened) = opening else {
            Issue.record("a share for an existing chat opened \(opening)")
            return
        }
        #expect(opened.id == target.id, "the share resolves to the chat that is on screen")
        #expect(screen.composer.draft == "half typed\n\nAlso this")
        #expect(await eventually { screen.composer.attachments.map(\.filename) == ["Report.pdf"] })
        #expect(await eventually { !FileManager.default.fileExists(atPath: share.directory.path) })

        let later = rig.session.makeChatViewModel(for: target)
        #expect(later.composer.draft.isEmpty && later.composer.attachments.isEmpty)
    }

    @Test("a share for the Bot Chat that is open reaches its composer at once")
    func botChatAlreadyOpen() async throws {
        let ops = BotProfile(name: "ops")
        let rig = Rig(bots: [BotProfile(name: "default", isDefault: true), ops])
        let screen = rig.session.makeChatViewModel(for: .bot(ops))
        let item = try rig.stage(destination: ShareDestination(profile: "ops", botChat: true), text: "Look at this", files: [])

        _ = try await rig.open(item)
        #expect(screen.composer.draft == "Look at this")
        #expect(rig.session.makeChatViewModel(for: .bot(ops)).composer.draft.isEmpty, "the share was not kept for a screen made later")
    }

    @Test("a group chat that no longer exists falls back to a new chat with the default agent")
    func groupChatThatIsGone() async throws {
        let rig = Rig()
        let item = try rig.stage(destination: ShareDestination(roomID: "nope"), text: "Keep this", files: [])

        let (_, opening) = try await rig.open(item)
        guard case let .chat(target) = opening, case .newChat = target else {
            Issue.record("expected a new chat, got \(opening)")
            return
        }
        #expect(rig.session.makeChatViewModel(for: target).composer.draft == "Keep this")
    }

    @Test("a group chat that cannot be asked about still opens, as a stub its screen fills in")
    func groupChatWhileOffline() async throws {
        let rig = Rig()
        rig.rooms.update { $0.errors["state"] = GatewayError.timeout(method: "groups.state") }
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Keep this", files: [])

        let (_, opening) = try await rig.open(item)
        guard case let .room(room) = opening else {
            Issue.record("expected the room, got \(opening)")
            return
        }
        #expect(room.roomID == "r1")
        #expect(try rig.roomModel(room).draft == "Keep this")
    }

    @Test("a group chat the Bots list already holds opens as that list knows it")
    func groupChatFromTheList() async throws {
        let rig = Rig()
        rig.rooms.seed(RoomEventFixture.room("r1", name: "Launch"))
        await rig.session.rooms?.loadIfNeeded()
        rig.rooms.update { $0.errors["state"] = GatewayError.timeout(method: "groups.state") }
        let item = try rig.stage(destination: ShareDestination(roomID: "r1"), text: "Look", files: [])

        let (_, opening) = try await rig.open(item)
        guard case let .room(room) = opening else {
            Issue.record("expected the room, got \(opening)")
            return
        }
        #expect(room.name == "Launch", "no call to the gateway is needed")
    }
}
