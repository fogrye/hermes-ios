// swiftlint:disable line_length - test rows spell out whole paths
import Foundation
import HermesCore
import Testing
@testable import HermesChat

private let cwd = "/tmp/hermes-ios/art-repos/demo"

/// Which artifact a link in the chat opens, at which version, and the page of a file the chat only names. The captured chat
/// (see `ArtifactDerivationTests`) has `greeter.py` (edited in turn 2, written again in turn 3), `new_module.py` (created and
/// edited in turn 1), `index.html` (created in turn 1, edited in turn 2) and `chart.png` (produced and delivered in turn 1,
/// delivered again in turn 4).
@Suite("Artifacts – links")
struct ArtifactResolutionTests {
    private let transcript = ChatTranscript(history: (try? Fixture.rawMessages("artifacts-session-messages.json")) ?? [])

    private var items: [TranscriptItem] { transcript.items }
    private var set: ArtifactSet { ArtifactDerivation.derive(items: items, cwd: cwd) }

    private func file(_ path: String, name: String? = nil) -> ArtifactReference {
        ArtifactReference(kind: .file, raw: path, name: name)
    }

    private func source(turn: Int, item: String = "elsewhere") -> ArtifactSource {
        ArtifactSource(itemID: item, turn: turn)
    }

    // MARK: Matching

    @Test("an absolute path, a path relative to the chat's folder and the host's /private spelling find the same artifact")
    func matchesByPath() throws {
        let absolute = try #require(set.link(for: file("\(cwd)/src/greeter.py"), cwd: cwd, source: nil))
        #expect(absolute.isListed && absolute.artifact.id == "path:\(cwd)/src/greeter.py")
        let relative = try #require(set.link(for: file("src/greeter.py"), cwd: cwd, source: nil))
        #expect(relative.artifact.id == absolute.artifact.id)
        let dotted = try #require(set.link(for: file("./src/greeter.py"), cwd: cwd, source: nil))
        #expect(dotted.artifact.id == absolute.artifact.id)
        let spelledPrivate = try #require(set.link(for: file("/private" + cwd + "/src/greeter.py"), cwd: cwd, source: nil))
        #expect(spelledPrivate.artifact.id == absolute.artifact.id)
        let quoted = try #require(set.link(for: file("`src/greeter.py`"), cwd: cwd, source: nil))
        #expect(quoted.artifact.id == absolute.artifact.id)
    }

    @Test("an attachment is matched by its path; a MEDIA delivery by the path in the tag")
    func matchesAttachmentsAndMedia() throws {
        let items: [TranscriptItem] = [
            .user(UserMessage(id: "u1", text: "look", attachments: [MessageAttachment(kind: .file, path: "attachments/spec.pdf", name: "spec.pdf")])),
            .assistant(AssistantMessage(id: "a1", text: "Here: MEDIA:/work/out/plot.png")),
        ]
        let set = ArtifactDerivation.derive(items: items, cwd: "/work")
        let attachment = try #require(set.link(
            for: ArtifactReference(kind: .attachment, raw: "attachments/spec.pdf", name: "spec.pdf"), cwd: "/work",
            source: ArtifactSource(itemID: "u1", turn: 1)
        ))
        #expect(attachment.isListed && attachment.artifact.kind == .attachment && attachment.event.itemID == "u1")
        let media = try #require(set.link(
            for: ArtifactReference(kind: .media, raw: "/work/out/plot.png"), cwd: "/work", source: ArtifactSource(itemID: "a1", turn: 1)
        ))
        #expect(media.isListed && media.artifact.kind == .media && media.event.action == .delivered)
    }

    @Test("a web address matches a delivered picture and is otherwise its own page")
    func matchesWebAddresses() throws {
        let items: [TranscriptItem] = [
            .user(UserMessage(id: "u1", text: "draw")),
            .assistant(AssistantMessage(id: "a1", text: "![cat](https://example.com/cat.png)")),
        ]
        let set = ArtifactDerivation.derive(items: items, cwd: "/work")
        let found = try #require(set.link(for: ArtifactReference(kind: .media, raw: "https://example.com/cat.png"), cwd: "/work", source: nil))
        #expect(found.isListed && found.artifact.url == "https://example.com/cat.png")
        let other = try #require(set.link(for: ArtifactReference(kind: .media, raw: "https://example.com/dog.png"), cwd: "/work", source: nil))
        #expect(!other.isListed && other.artifact.title == "dog.png" && other.artifact.url == "https://example.com/dog.png")
    }

    // MARK: Version

    @Test("the link opens at the version of the turn it was made in")
    func versionFollowsTheTurn() throws {
        let path = "\(cwd)/src/greeter.py"
        let inTurn2 = try #require(set.link(for: file(path), cwd: cwd, source: source(turn: 2)))
        #expect(inTurn2.event.action == .edited && inTurn2.event.turn == 2)
        let inTurn3 = try #require(set.link(for: file(path), cwd: cwd, source: source(turn: 3)))
        #expect(inTurn3.event.action == .wrote && inTurn3.event.turn == 3)
        let later = try #require(set.link(for: file(path), cwd: cwd, source: source(turn: 5)))
        #expect(later.event == inTurn3.event, "a later turn sees the newest state")
        let before = try #require(set.link(for: file(path), cwd: cwd, source: source(turn: 1)))
        #expect(before.event == inTurn3.event, "a link older than the artifact shows what the file is now")
        let none = try #require(set.link(for: file(path), cwd: cwd, source: nil))
        #expect(none.event == inTurn3.event)
    }

    @Test("two changes in one turn: the tapped item's own change, else the turn's last")
    func sameTurnPrefersTheTappedItem() throws {
        let module = try #require(set.artifact(id: "path:\(cwd)/src/new_module.py"))
        #expect(module.events.map(\.turn) == [1, 1])
        let created = module.events[0], edited = module.events[1]
        let fromCreate = try #require(set.link(for: file(module.path ?? ""), cwd: cwd, source: source(turn: 1, item: created.itemID)))
        #expect(fromCreate.event == created)
        let fromEdit = try #require(set.link(for: file(module.path ?? ""), cwd: cwd, source: source(turn: 1, item: edited.itemID)))
        #expect(fromEdit.event == edited)
        let fromReply = try #require(set.link(for: file(module.path ?? ""), cwd: cwd, source: source(turn: 1)))
        #expect(fromReply.event == edited)
    }

    @Test("a tool row of an edit opens on the changes; a creation, a reply and an attachment do not")
    func opensOnChanges() throws {
        let module = try #require(set.artifact(id: "path:\(cwd)/src/new_module.py"))
        let created = module.events[0], edited = module.events[1]
        let edit = try #require(set.link(for: file(module.path ?? ""), cwd: cwd, source: source(turn: 1, item: edited.itemID)))
        #expect(edit.showsChanges)
        let creation = try #require(set.link(for: file(module.path ?? ""), cwd: cwd, source: source(turn: 1, item: created.itemID)))
        #expect(!creation.showsChanges)
        let reply = try #require(set.link(for: file(module.path ?? ""), cwd: cwd, source: source(turn: 1, item: "a-reply")))
        #expect(!reply.showsChanges)
    }

    @Test("the text version in force at an event")
    func versionAtEvent() {
        func event(_ sequence: Int, content: String?) -> ArtifactEvent {
            ArtifactEvent(id: "e\(sequence)", action: .shown, turn: sequence, itemID: "i\(sequence)", content: content, sequence: sequence)
        }
        let artifact = Artifact(
            id: "page:html:x", kind: .page, title: "x", location: .inline, language: "html",
            events: [event(1, content: "one"), event(5, content: "two"), event(6, content: nil), event(9, content: "three")]
        )
        #expect(artifact.version(at: event(6, content: nil))?.content == "two")
        #expect(artifact.version(at: event(9, content: "three"))?.content == "three")
        #expect(artifact.version(at: event(0, content: nil))?.content == "one")
        let link = ArtifactSet(artifacts: [artifact]).link(for: file("/x"), cwd: nil, source: nil)
        #expect(link?.isListed == false)
    }

    // MARK: Plain files

    @Test("a file the chat only names gets a page of its own: no history, nothing listed")
    func plainFile() throws {
        let link = try #require(set.link(for: file("README.md"), cwd: cwd, source: ArtifactSource(itemID: "row-9", turn: 4)))
        #expect(!link.isListed && !link.showsChanges)
        #expect(link.artifact.id == "path:\(cwd)/README.md")
        #expect(link.artifact.path == "\(cwd)/README.md" && link.artifact.title == "README.md")
        #expect(link.artifact.events == [link.event] && link.event.action == .referenced)
        #expect(link.event.itemID == "row-9" && link.event.turn == 4)
        #expect(set.artifact(id: link.artifact.id) == nil)
        #expect(link.artifact.editCount == 0 && !link.artifact.wasMade)
    }

    @Test("an attachment the chat did not list keeps its own name")
    func plainAttachment() throws {
        let link = try #require(ArtifactSet().link(
            for: ArtifactReference(kind: .attachment, raw: "/work/in/Report Q3.xlsx", name: "Report Q3.xlsx"), cwd: "/work", source: nil
        ))
        #expect(!link.isListed && link.artifact.title == "Report Q3.xlsx" && link.artifact.kind == .attachment)
        #expect(link.event.itemID.isEmpty)
    }

    @Test("what cannot be a host file does not resolve")
    func unresolvable() {
        #expect(ArtifactSet().link(for: file("notes.txt"), cwd: nil, source: nil) == nil, "relative, and no folder to resolve it against")
        #expect(ArtifactSet().link(for: file("~/notes.txt"), cwd: cwd, source: nil) == nil)
        #expect(ArtifactSet().link(for: file("../../../../etc/passwd"), cwd: "/work", source: nil) == nil)
        #expect(ArtifactSet().link(for: file(""), cwd: cwd, source: nil) == nil)
    }

    @Test("an attachment or delivery with a path that no folder can place is still tried as the host spelled it")
    func hostSpelledPaths() throws {
        let attachment = try #require(ArtifactSet().link(
            for: ArtifactReference(kind: .attachment, raw: "attachments/notes.txt", name: "notes.txt"), cwd: nil, source: nil
        ))
        #expect(attachment.artifact.path == "attachments/notes.txt" && attachment.artifact.title == "notes.txt")
        #expect(ArtifactSet().link(for: ArtifactReference(kind: .media, raw: "~/x.png"), cwd: nil, source: nil) == nil)
        #expect(ArtifactSet().link(for: ArtifactReference(kind: .attachment, raw: "local:ABC", name: "a.png"), cwd: nil, source: nil) == nil)
    }

    @Test("a file that exists on this device only has a page of its own")
    func onDevice() {
        let link = ArtifactLink.onDevice(path: "local:ABC", name: "scan.pdf", source: ArtifactSource(itemID: "local-1", turn: 2))
        #expect(!link.isListed && link.artifact.title == "scan.pdf" && link.artifact.kind == .attachment)
        #expect(link.artifact.id == "device:local:ABC" && link.event.itemID == "local-1" && link.event.turn == 2)
    }

    // MARK: Turns

    @Test("an item's turn counts the user messages up to it, as the derivation does")
    func turnOfItem() throws {
        let items = items
        let users = items.filter { if case .user = $0 { true } else { false } }
        #expect(users.count >= 3)
        #expect(ArtifactDerivation.turn(ofItem: users[0].id, in: items) == 1)
        #expect(ArtifactDerivation.turn(ofItem: users[2].id, in: items) == 3)
        let afterSecond = try #require(items.drop { $0.id != users[1].id }.dropFirst().first)
        #expect(ArtifactDerivation.turn(ofItem: afterSecond.id, in: items) == 2)
        #expect(ArtifactDerivation.turn(ofItem: "nope", in: items) == nil)
        // Every event's turn is the turn of its item.
        for artifact in set.artifacts {
            for event in artifact.events {
                #expect(ArtifactDerivation.turn(ofItem: event.itemID, in: items) == event.turn)
            }
        }
    }
}
// swiftlint:enable line_length
