// swiftlint:disable line_length - fixtures and scripted fakes spell out whole values
import Foundation
import HermesCore
import Testing
@testable import Hermes

/// Files in a group chat's composer: read in order, limited the way the gateway limits a message, uploaded when the message
/// is sent, listed on the message, kept for a resend and given back on Discard.
@MainActor
struct RoomAttachmentsViewModelTests {
    private typealias Fixture = RoomEventFixture

    private func makeModel() -> (RoomViewModel, FakeRoomService) {
        let service = FakeRoomService()
        let room = Fixture.room("r1")
        service.seed(room)
        return (RoomViewModel(room: room, service: service, sleep: ManualSleeper().sleep, now: { testNow }), service)
    }

    private func file(_ name: String, bytes: Int = 4, kind: PendingAttachment.Kind = .file, mime: String = "text/plain") -> PendingAttachment {
        PendingAttachment(kind: kind, data: Data(repeating: 0x41, count: bytes), filename: name, mimeType: mime)
    }

    private func load(_ file: PendingAttachment) -> @concurrent @Sendable () async throws -> PendingAttachment { { file } }

    // MARK: Composer

    @Test func filesAreKeptInTheOrderTheyWereAskedForWhicheverIsReadFirst() async {
        let (model, _) = makeModel()
        let task = model.attach(inOrder: [load(file("a.txt")), load(file("b.txt")), load(file("c.txt"))])
        #expect(model.loadingAttachmentCount == 3)
        await task.value
        #expect(model.attachments.map(\.filename) == ["a.txt", "b.txt", "c.txt"])
        #expect(model.loadingAttachmentCount == 0 && model.attachmentError == nil)
    }

    @Test func sendWaitsForFilesStillBeingRead() async {
        let (model, _) = makeModel()
        model.draft = "see this"
        let task = model.attach(inOrder: [load(file("a.txt"))])
        #expect(!model.canSend, "the chip for the file is there but its bytes are not")
        await task.value
        #expect(model.canSend)
    }

    @Test func aMessageCanHoldOnlyFiles() async {
        let (model, _) = makeModel()
        #expect(!model.canSend)
        await model.attach(inOrder: [load(file("a.txt"))]).value
        #expect(model.draft.isEmpty && model.canSend)
    }

    @Test func aFileThatFailedToLoadSaysSoAndTheOthersStay() async {
        struct Broken: LocalizedError { var errorDescription: String? { "That file can't be read." } }
        let (model, _) = makeModel()
        let broken: @concurrent @Sendable () async throws -> PendingAttachment = { throw Broken() }
        await model.attach(inOrder: [load(file("a.txt")), broken]).value
        #expect(model.attachments.map(\.filename) == ["a.txt"])
        #expect(model.attachmentError == "That file can't be read.")
    }

    @Test func aMessageTakesNoMoreThanEightFiles() async {
        let (model, _) = makeModel()
        await model.attach(inOrder: (1...10).map { load(file("f\($0).txt")) }).value
        #expect(model.attachments.count == RoomAttachment.maxPerMessage)
        #expect(model.attachmentError?.contains("up to 8 files") == true)
    }

    @Test func aFileOverTheLimitIsRefusedByName() async {
        let (model, _) = makeModel()
        await model.attach(inOrder: [load(file("big.bin", bytes: RoomAttachment.maxBytes + 1)), load(file("ok.txt"))]).value
        #expect(model.attachments.map(\.filename) == ["ok.txt"])
        #expect(model.attachmentError?.hasPrefix("big.bin is larger than") == true)
    }

    @Test func theFilesTogetherStayUnderTheMessageLimit() async {
        let (model, _) = makeModel()
        let eachJustUnderTheFileLimit = RoomAttachment.maxBytes
        await model.attach(inOrder: [
            load(file("one.bin", bytes: eachJustUnderTheFileLimit)),
            load(file("two.bin", bytes: RoomAttachment.maxTotalBytes - eachJustUnderTheFileLimit)),
            load(file("three.bin", bytes: 1)),
        ]).value
        #expect(model.attachments.map(\.filename) == ["one.bin", "two.bin"])
        #expect(model.attachmentError?.contains("together") == true)
    }

    @Test func removingAFileTakesItOutAndClearsTheMessage() async throws {
        let (model, _) = makeModel()
        await model.attach(inOrder: [load(file("a.txt")), load(file("b.txt"))]).value
        model.attachmentError = "old"
        model.removeAttachment(id: try #require(model.attachments.first).id)
        #expect(model.attachments.map(\.filename) == ["b.txt"] && model.attachmentError == nil)
    }

    // MARK: Sending

    @Test func sendingUploadsEachFileThenPostsTheMessageWithTheirManifest() async throws {
        let (model, service) = makeModel()
        model.draft = "see attached"
        let photo = file("IMG_1.jpg", bytes: 9, kind: .image, mime: "image/jpeg")
        await model.attach(inOrder: [load(file("note.pdf", mime: "application/pdf")), load(photo)]).value
        await model.open()

        let id = try #require(model.queueDraft())
        #expect(model.draft.isEmpty && model.attachments.isEmpty, "the composer is empty while the message is on its way")
        guard case let .pending(message) = try #require(model.rows.last) else { Issue.record("expected a pending row"); return }
        #expect(message.files.map(\.filename) == ["note.pdf", "IMG_1.jpg"] && message.phase == .sending)
        await model.deliver(id)

        let uploads = service.read(\.uploads)
        #expect(uploads.map(\.name) == ["note.pdf", "IMG_1.jpg"])
        #expect(uploads.map(\.kind) == [.pdf, .image])
        #expect(uploads.map(\.mime) == ["application/pdf", "image/jpeg"])
        #expect(uploads[1].data.count == 9)
        let sent = try #require(service.read(\.sent).first)
        #expect(sent.text == "see attached" && sent.attachments.map(\.name) == ["note.pdf", "IMG_1.jpg"])
        #expect(sent.attachments.map(\.kind) == [.pdf, .image])

        // The log holds it now: the row that replaces the pending one lists the files.
        guard case let .user(logged) = try #require(model.rows.last) else { Issue.record("expected the logged message"); return }
        #expect(logged.text == "see attached" && logged.attachments.map(\.name) == ["note.pdf", "IMG_1.jpg"])
        #expect(model.pending.isEmpty)
    }

    @Test func aMessageWithFilesOnlySendsWithEmptyText() async throws {
        let (model, service) = makeModel()
        await model.attach(inOrder: [load(file("a.txt"))]).value
        await model.send()
        let sent = try #require(service.read(\.sent).first)
        #expect(sent.text.isEmpty && sent.attachments.map(\.name) == ["a.txt"])
    }

    @Test func aTextOnlyMessageUploadsNothing() async {
        let (model, service) = makeModel()
        model.draft = "hello"
        await model.send()
        #expect(service.count("upload") == 0 && service.read(\.sent).first?.attachments.isEmpty == true)
    }

    @Test func aFailedUploadPostsNothingAndANewTryUploadsAgain() async throws {
        let (model, service) = makeModel()
        model.draft = "see attached"
        await model.attach(inOrder: [load(file("a.txt"))]).value
        service.update { $0.onceErrors["upload"] = GatewayError.rpc(code: 5121, message: "attachment storage is full") }
        await model.send()

        let failed = try #require(model.pending.first)
        guard case .failed = failed.phase else { Issue.record("expected a failed message, got \(failed.phase)"); return }
        #expect(service.count("send") == 0, "a message whose files are not stored is not posted")

        await model.resend(failed.id)
        #expect(service.count("upload") == 2 && service.count("send") == 1)
        #expect(service.read(\.sent).first?.attachments.map(\.name) == ["a.txt"])
    }

    @Test func aResendAfterAnUncertainPostDoesNotUploadTheFilesAgain() async throws {
        let (model, service) = makeModel()
        model.draft = "see attached"
        await model.attach(inOrder: [load(file("a.txt"))]).value
        service.update { $0.onceErrors["send"] = GatewayError.timeout(method: "groups.send") }
        await model.send()

        let uncertain = try #require(model.pending.first)
        #expect(uncertain.phase == .uncertain && uncertain.stored?.map(\.name) == ["a.txt"])
        await model.resend(uncertain.id)
        #expect(service.count("upload") == 1, "the stored files are the message's manifest")
        #expect(service.count("send") == 2, "the same message id: the gateway posts it once")
    }

    @Test func discardingAFailedMessageGivesItsFilesAndTextBackToTheComposer() async throws {
        let (model, service) = makeModel()
        model.draft = "see attached"
        await model.attach(inOrder: [load(file("a.txt")), load(file("b.txt"))]).value
        service.update { $0.errors["upload"] = GatewayError.rpc(code: 5121, message: "nope") }
        await model.send()
        let failed = try #require(model.pending.first)

        model.discard(failed.id)
        #expect(model.pending.isEmpty && model.draft == "see attached")
        #expect(model.attachments.map(\.filename) == ["a.txt", "b.txt"])
    }

    @Test func aRoomThatIsGoneWhileUploadingEndsTheRoom() async {
        let (model, service) = makeModel()
        await model.attach(inOrder: [load(file("a.txt"))]).value
        service.update { $0.rooms.removeAll() }
        await model.send()
        #expect(model.isGone)
    }

    // MARK: Names

    @Test func theUploadNameIsABareName() {
        #expect(RoomViewModel.uploadName("Report.pdf") == "Report.pdf")
        #expect(RoomViewModel.uploadName("a/b\\c.txt") == "a-b-c.txt")
        #expect(RoomViewModel.uploadName("  spaced.txt \n") == "spaced.txt")
        #expect(RoomViewModel.uploadName("line\nbreak.txt") == "line-break.txt")
        #expect(RoomViewModel.uploadName("") == "file")
        #expect(RoomViewModel.uploadName("..") == "file")
        #expect(RoomViewModel.uploadName(String(repeating: "x", count: 300)).count == 255)
    }
}
// swiftlint:enable line_length
