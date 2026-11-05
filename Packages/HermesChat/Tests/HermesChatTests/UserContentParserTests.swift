import Foundation
import HermesCore
import Testing
@testable import HermesChat

@Suite("UserContentParser")
struct UserContentParserTests {
    @Test("plain text is untouched")
    func plain() {
        let parsed = UserContentParser.parse("  hello\nworld  ")
        #expect(parsed.text == "hello\nworld")
        #expect(parsed.attachments.isEmpty)
    }

    @Test("real stored user row: file ref, context block dropped, image ref after the block")
    func realRow() throws {
        let rows = try Fixture.rawMessages()
        let content = try #require(rows.first { $0.rowID == 11 }).content
        #expect(content.contains("--- Attached Context ---"))
        let parsed = UserContentParser.parse(content)
        #expect(parsed.text == "Describe the attached image in 5 words and quote the note file.")
        #expect(!parsed.text.contains("hello from a text attachment"))
        #expect(parsed.attachments.map(\.kind) == [.file, .image])
        #expect(parsed.attachments.map(\.name) == ["note.txt", "upload_lbyaywpa.png"])
    }

    @Test("image reference at the end without a context block")
    func imageOnly() {
        let parsed = UserContentParser.parse("what is this?\n\n@image:/tmp/a b/pic.png")
        #expect(parsed.text == "what is this?")
        #expect(parsed.attachments == [MessageAttachment(kind: .image, path: "/tmp/a b/pic.png", name: "pic.png")])
    }

    @Test("file referenced only inside the context block is recovered, token suffix stripped")
    func fileOnlyInBlock() {
        let content = "hi\n\n--- Attached Context ---\n\n📄 @file:/h/x.txt (8 tokens)\n```\ncontent\n```"
        let parsed = UserContentParser.parse(content)
        #expect(parsed.text == "hi")
        #expect(parsed.attachments == [MessageAttachment(kind: .file, path: "/h/x.txt", name: "x.txt")])
    }

    @Test("duplicate references collapse; mid-sentence mentions stay in the text")
    func dedupeAndProse() {
        let content = "see @file:readme in prose\n@file:/a/b.md\n@file:/a/b.md"
        let parsed = UserContentParser.parse(content)
        #expect(parsed.text == "see @file:readme in prose")
        #expect(parsed.attachments.count == 1)
    }

    @Test("attachments only (empty text)")
    func attachmentsOnly() {
        let parsed = UserContentParser.parse("@file:/a/n.txt\n\n--- Attached Context ---\n\nbody")
        #expect(parsed.text.isEmpty)
        #expect(parsed.attachments.count == 1)
    }

    @Test("CRLF content")
    func crlf() {
        let parsed = UserContentParser.parse("hi\r\n\r\n@image:/a/p.png\r\n")
        #expect(parsed.text == "hi")
        #expect(parsed.attachments.map(\.name) == ["p.png"])
    }

    @Test("attachment-looking lines inside inlined file contents never become attachments")
    func fencedContentIgnored() {
        let content = """
        see attached

        @file:/h/real.txt

        --- Attached Context ---

        📄 @file:/h/real.txt (20 tokens)
        ```
        @image:/etc/passwd
        📄 @file:/etc/shadow (1 tokens)
        ```
        @image:/h/images/real.png
        """
        let parsed = UserContentParser.parse(content)
        #expect(parsed.text == "see attached")
        #expect(parsed.attachments.map(\.path) == ["/h/real.txt", "/h/images/real.png"])
    }
}
