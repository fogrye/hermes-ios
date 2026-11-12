import Foundation
import Testing
@testable import HermesCore

@Suite("Room attachments")
struct RoomAttachmentsTests {
    private static let user = RoomActor(kind: .user, id: "desktop")

    // The log row of a message with a file, as a live 0.23.0 dashboard holds it: the manifest exactly as it was sent.
    private static let logRow = """
    {"room_id":"room-1","seq":15,"event_id":"user:3abe","kind":"message.user","actor":{"id":"desktop","kind":"user"},
     "payload":{"attachments":[{"attachment_id":"att_1fb28c653535b0a143a54f51c14953a5","kind":"pdf",\
                "mime":"application/pdf","name":"note.pdf","size":24}],
                "text":"see attached","thread_id":"main"},"created_at":1794472829.4}
    """

    private func event(_ json: String) throws -> RoomEvent {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        return try #require(RoomEvent(json: value))
    }

    @Test func aLogRowCarriesItsManifest() throws {
        let row = try event(Self.logRow)
        #expect(row.attachments == [RoomAttachment(
            attachmentID: "att_1fb28c653535b0a143a54f51c14953a5", kind: .pdf, name: "note.pdf", mime: "application/pdf", size: 24
        )])
    }

    @Test func aMessageWithoutFilesHasNone() {
        let row = RoomEvent(
            roomID: "r", seq: 1, eventID: "u", kind: .messageUser, actor: Self.user,
            payload: .object(["text": .string("hi"), "thread_id": .string("t")])
        )
        #expect(row.attachments.isEmpty)
    }

    @Test func anEntryWithoutAnIDOrANameIsLeftOut() {
        let row = RoomEvent(
            roomID: "r", seq: 1, eventID: "u", kind: .messageUser, actor: Self.user,
            payload: .object(["text": .string("hi"), "attachments": .array([
                .object(["name": .string("no-id.txt")]),
                .object(["attachment_id": .string("att_1")]),
                .object(["attachment_id": .string("att_2"), "name": .string("ok.txt"), "kind": .string("future-kind")]),
            ])])
        )
        #expect(row.attachments.map(\.attachmentID) == ["att_2"])
        #expect(row.attachments.first?.kind == .file, "a kind the server adds later reads as a file")
    }

    @Test func theManifestTakesExactlyTheFiveFieldsTheServerAccepts() {
        let file = RoomAttachment(attachmentID: "att_1", kind: .image, name: "a.jpg", mime: "image/jpeg", size: 7)
        #expect(file.wireJSON == .object([
            "attachment_id": .string("att_1"), "kind": .string("image"), "name": .string("a.jpg"),
            "mime": .string("image/jpeg"), "size": .number(7),
        ]))
    }

    @Test func theKindFollowsTheMIMEType() {
        #expect(RoomAttachment.kind(forMIME: "image/jpeg") == .image)
        #expect(RoomAttachment.kind(forMIME: "IMAGE/PNG") == .image)
        #expect(RoomAttachment.kind(forMIME: "application/pdf") == .pdf)
        #expect(RoomAttachment.kind(forMIME: "text/plain") == .file)
        #expect(RoomAttachment.kind(forMIME: "application/octet-stream") == .file)
    }

    @Test func aMessageThatHoldsOnlyFilesIsStillInTheTranscript() throws {
        let only = RoomEvent(
            roomID: "r", seq: 1, eventID: "u", kind: .messageUser, actor: Self.user,
            payload: .object([
                "text": .string(""), "thread_id": .string("t"),
                "attachments": .array([
                    RoomAttachment(attachmentID: "att_1", kind: .image, name: "IMG_1.jpg", mime: "image/jpeg", size: 1).wireJSON,
                ]),
            ])
        )
        let transcript = RoomTranscript(events: [only])
        guard case let .user(message) = try #require(transcript.items.first) else {
            Issue.record("expected the user's message")
            return
        }
        #expect(message.text.isEmpty && message.attachments.map(\.name) == ["IMG_1.jpg"])
        #expect(transcript.lastMessage?.text == "IMG_1.jpg", "the list previews the file's name")
    }

    @Test func aMessageWithNeitherTextNorFilesIsNotARow() {
        let empty = RoomEvent(
            roomID: "r", seq: 1, eventID: "u", kind: .messageUser, actor: Self.user, payload: .object(["thread_id": .string("t")])
        )
        #expect(RoomTranscript(events: [empty]).items.isEmpty)
    }

    @Test func aMessageWithTextAndFilesPreviewsItsText() throws {
        let transcript = RoomTranscript(events: [try event(Self.logRow)])
        #expect(transcript.lastMessage?.text == "see attached")
        guard case let .user(message) = try #require(transcript.items.first) else {
            Issue.record("expected the user's message")
            return
        }
        #expect(message.attachments.count == 1)
    }
}
