import Foundation
import HermesChat
import HermesCore
import Testing
@testable import Hermes

/// Which page a file link in the chat opens, and the model behind that page.
@MainActor
@Suite("File viewer")
struct FileViewerTests {
    private let folder = "/work"

    private var items: [TranscriptItem] {
        let date = Date(timeIntervalSince1970: 100)
        return [
            .user(UserMessage(id: "u1", text: "write it", timestamp: date)),
            .tool(ToolActivity(
                id: "t1", name: "write_file", arguments: .object(["path": .string("a.py"), "content": .string("x = 1\n")]),
                result: .object(["success": .bool(true)]), status: .succeeded, startedAt: date, duration: 1
            )),
            .assistant(AssistantMessage(id: "a1", text: "see `a.py`", timestamp: date)),
            .user(UserMessage(id: "u2", text: "again", timestamp: date)),
            .tool(ToolActivity(
                id: "t2", name: "write_file", arguments: .object(["path": .string("a.py"), "content": .string("x = 2\n")]),
                result: .object(["success": .bool(true)]), status: .succeeded, startedAt: date, duration: 1
            )),
            .assistant(AssistantMessage(id: "a2", text: "done", timestamp: date)),
        ]
    }

    private func input() -> ArtifactsInput {
        ArtifactsInput(
            items: items, folder: folder, stamp: .init(itemCount: items.count, lastItemID: "a2", eventCount: 0, folder: folder)
        )
    }

    private func link(_ raw: String, kind: ArtifactReference.Kind = .file, from item: String?) -> ArtifactLink? {
        let input = input()
        let set = ArtifactDerivation.derive(items: input.items, cwd: folder)
        return ChatViewModel.fileViewerLink(reference: ArtifactReference(kind: kind, raw: raw), source: item, in: input, set: set)
    }

    @Test("a path in a reply opens the file's artifact at the version of that reply's turn")
    func versionOfTheTurn() throws {
        let first = try #require(link("a.py", from: "a1"))
        let second = try #require(link("/work/a.py", from: "a2"))
        #expect(first.isListed && second.isListed)
        #expect(first.artifact.id == second.artifact.id)
        #expect(first.event.itemID == "t1" && first.version?.content == "x = 1\n")
        #expect(second.event.itemID == "t2" && second.version?.content == "x = 2\n")
    }

    @Test("a tool row opens the version of its own call")
    func toolRow() throws {
        #expect(try #require(link("a.py", from: "t1")).event.itemID == "t1")
        #expect(try #require(link("a.py", from: "t2")).event.itemID == "t2")
    }

    @Test("a file the chat did not make opens a page built for it; an unplaceable path opens nothing")
    func plainFile() throws {
        let plain = try #require(link("notes/todo.txt", from: "a1"))
        #expect(!plain.isListed && plain.artifact.path == "/work/notes/todo.txt" && plain.event.itemID == "a1")
        #expect(link("~/x", from: "a1") == nil)
    }

    @Test("the viewer's model finds its focus, keeps a plain file's state to itself and the first frame knows the listing")
    func focusModel() async throws {
        let plain = try #require(link("notes/todo.txt", from: "a1"))
        let entry = FileEntry(name: "todo.txt", path: "/work/notes/todo.txt", isDirectory: false, size: 12)
        let local = URL(fileURLWithPath: "/tmp/x.pdf")
        let model = ArtifactsModel(
            index: ArtifactsIndex(), files: nil, focus: .init(artifact: plain.artifact, isListed: false, local: local, entry: entry)
        ) { input() }
        #expect(model.artifact(id: plain.artifact.id) == plain.artifact)
        #expect(model.state(of: plain.artifact)?.entry == entry)
        #expect(model.localFile(of: plain.artifact) == local)
        await model.refresh()
        #expect(model.artifact(id: plain.artifact.id) == plain.artifact, "still there after the chat's derivation")
        #expect(model.set.artifact(id: plain.artifact.id) == nil, "a plain file never joins the chat's list")
    }
}
