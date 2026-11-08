// swiftlint:disable line_length - test rows spell out whole results and frames
import Foundation
import HermesCore
import Testing
@testable import HermesChat
@testable import HermesGateway

private let cwd = "/tmp/hermes-ios/art-repos/demo"

/// What a transcript of a chat made, from a real captured chat (a mock-provider turn sequence on an isolated 0.23.0 dashboard
/// that creates, patches and overwrites files, runs a command, delivers a picture and answers with code) and from small
/// synthetic ones for the rules that capture does not exercise.
@Suite("Artifacts – derivation")
struct ArtifactDerivationTests {
    private func real() throws -> ArtifactSet {
        let transcript = ChatTranscript(history: try Fixture.rawMessages("artifacts-session-messages.json"))
        return ArtifactDerivation.derive(items: transcript.items, cwd: cwd)
    }

    private func summary(_ artifact: Artifact) -> [String] {
        artifact.events.map { "\($0.action)@\($0.turn)" }
    }

    // MARK: Real chat

    @Test("a real chat: files with their events, the command's outputs, delivered media, code and pages")
    func realChat() throws {
        let set = try real()
        let byID = Dictionary(uniqueKeysWithValues: set.artifacts.map { ($0.id, $0) })
        #expect(Set(byID.keys) == [
            "path:\(cwd)/src/new_module.py", "path:\(cwd)/web/index.html", "path:\(cwd)/docs/NOTES.md", "path:\(cwd)/src/greeter.py",
            "path:\(cwd)/out/chart.png", "path:\(cwd)/out/report.csv", "path:\(cwd)/out/gone.pdf",
            "code:python:load", "code:swift:order", "page:html:hermes-demo-page", "page:svg:traffic-light",
        ])

        let module = try #require(byID["path:\(cwd)/src/new_module.py"])
        #expect(module.kind == .file)
        #expect(summary(module) == ["created@1", "edited@1"])
        #expect(module.first.diff?.isCreation == true)
        #expect(module.first.diff?.added == 13)
        #expect(module.latest.diff?.added == 1 && module.latest.diff?.removed == 1)
        #expect(module.latest.diff?.text.contains("+def retry(fn, attempts=5, delay=0.1):") == true)
        #expect(module.editCount == 1)
        #expect(module.editStats.added == 1 && module.editStats.removed == 1)

        let page = try #require(byID["path:\(cwd)/web/index.html"])
        #expect(summary(page) == ["created@1", "edited@2"])

        // An overwrite that changed text is an edit with its diff; writing the same text again stored no diff.
        let greeter = try #require(byID["path:\(cwd)/src/greeter.py"])
        #expect(summary(greeter) == ["edited@2", "wrote@3"])
        #expect(greeter.first.diff?.added == 2 && greeter.first.diff?.removed == 2)
        #expect(greeter.latest.diff == nil)

        // The command said `wrote: …` for both files, and delivered the picture with a MEDIA tag in the reply.
        let chart = try #require(byID["path:\(cwd)/out/chart.png"])
        #expect(chart.kind == .file)
        #expect(summary(chart) == ["produced@1", "delivered@1", "delivered@4"])
        #expect(summary(try #require(byID["path:\(cwd)/out/report.csv"])) == ["produced@1"])

        // A MEDIA tag for a file only the reply names is media, not a file the chat made.
        let gone = try #require(byID["path:\(cwd)/out/gone.pdf"])
        #expect(gone.kind == .media)
        #expect(gone.wasMade == false)

        let python = try #require(byID["code:python:load"])
        #expect(python.kind == .code && python.language == "python" && python.title == "load")
        #expect(python.versions.count == 1, "the same block repeated in a later reply is not a new version")
        let html = try #require(byID["page:html:hermes-demo-page"])
        #expect(html.kind == .page && html.language == "html" && html.title == "Hermes demo page")
        let svg = try #require(byID["page:svg:traffic-light"])
        #expect(svg.kind == .page && svg.language == "svg")
        #expect(byID["code:swift:order"]?.title == "Order")
    }

    @Test("short snippets and command lines are not artifacts; links are not either")
    func realChatExcludes() throws {
        let set = try real()
        #expect(!set.artifacts.contains { $0.title.contains("pip") || $0.id.contains("NOTES.md") && $0.kind != .file })
        #expect(set.artifacts(of: .code).count == 2)
        #expect(set.artifacts(of: .attachment).isEmpty)
    }

    @Test("newest first, grouped by kind and by turn")
    func ordering() throws {
        let set = try real()
        let sequences = set.artifacts.map(\.latest.sequence)
        #expect(sequences == sequences.sorted(by: >))
        #expect(set.artifacts(of: .file).count == 6)
        #expect(set.artifacts(inTurn: 1).count == 7, "five files, the python block and the page")
        #expect(
            set.artifacts(inTurn: 5).map(\.id).sorted()
                == ["code:python:load", "code:swift:order", "page:html:hermes-demo-page", "page:svg:traffic-light"],
            "the blocks the reply shows again belong to the turn too"
        )
        #expect(set.turnsWithArtifacts.map(\.index) == [5, 4, 3, 2, 1])
        #expect(set.turns[1]?.title == "please build the module")
        #expect(set.turns[1]?.itemID == "row-1")
        #expect(set.turns[2]?.date != nil)
    }

    @Test("a live replay of the first turn derives the same artifacts as its stored history")
    func liveMatchesHistory() throws {
        var live = ChatTranscript()
        live.appendLocalUserMessage(id: "local-1", text: "please build the module", attachments: [], at: Date(timeIntervalSince1970: 2_000_000))
        live.updateDelivery(of: "local-1", to: .sent)
        live.setRunning(true, at: Date(timeIntervalSince1970: 2_000_000))
        var tick = 0.0
        for frame in try Fixture.frames("artifacts-live-build.jsonl") {
            guard case let .event(event) = frame, event.sessionID == "087599a3" else { continue }
            tick += 1
            live.apply(event, at: Date(timeIntervalSince1970: 2_000_000 + tick))
        }
        let fromLive = ArtifactDerivation.derive(items: live.items, cwd: cwd)
        let fromHistory = try real()

        func shape(_ set: ArtifactSet, turn: Int) -> [String] {
            set.artifacts.compactMap { artifact -> String? in
                let events = artifact.events.filter { $0.turn == turn }
                guard !events.isEmpty else { return nil }
                let described = events.map { "\($0.action):\($0.diff.map { "+\($0.added)-\($0.removed)" } ?? "-")" }
                return "\(artifact.id) \(described.joined(separator: ","))"
            }.sorted()
        }
        let expected = shape(fromHistory, turn: 1)
        #expect(!expected.isEmpty)
        #expect(shape(fromLive, turn: 1) == expected)
    }

    @Test("one turn derived on its own, as the turn row does, equals that turn of the whole chat")
    func perTurnSlice() throws {
        let transcript = ChatTranscript(history: try Fixture.rawMessages("artifacts-session-messages.json"))
        let items = transcript.items
        let whole = ArtifactDerivation.derive(items: items, cwd: cwd)
        let users = items.indices.filter { if case .user = items[$0] { true } else { false } }
        let start = users[3], end = users[4]
        let slice = ArtifactDerivation.derive(turnItems: items[start..<end], turn: 4, cwd: cwd)
        #expect(Set(slice.artifacts.map(\.id)) == Set(whole.artifacts(inTurn: 4).map(\.id)))
        #expect(slice.artifacts.allSatisfy { $0.events.allSatisfy { $0.turn == 4 } })
    }

    // MARK: Diffs

    @Test("an inline diff loses its colours, banner and arrow header")
    func inlineDiff() throws {
        let esc = "\u{1B}"
        let inline = "  ┊ review diff\n\(esc)[38;2;218;165;32ma//private/x/src/a.py → b//private/x/src/a.py\(esc)[0m\n"
            + "\(esc)[38;2;139;134;130m@@ -2,3 +2,3 @@\(esc)[0m\n\(esc)[38;2;184;134;11m keep\(esc)[0m\n"
            + "\(esc)[38;2;255;255;255;48;2;119;20;20m-old\(esc)[0m\n\(esc)[38;2;255;255;255;48;2;19;87;20m+new\(esc)[0m"
        let sections = ArtifactDiffText.sections(from: inline)
        #expect(sections.count == 1)
        #expect(sections[0].path == "/private/x/src/a.py")
        #expect(sections[0].diff.text == "--- a//private/x/src/a.py\n+++ b//private/x/src/a.py\n@@ -2,3 +2,3 @@\n keep\n-old\n+new\n")
        #expect(sections[0].diff.added == 1 && sections[0].diff.removed == 1)
        #expect(!sections[0].diff.isCreation)
        #expect(!sections[0].diff.text.contains(esc))
    }

    @Test("a raw unified diff splits per file; /dev/null and an empty old side mark a creation")
    func unifiedDiff() {
        let raw = """
        --- a/src/one.py
        +++ b/src/one.py
        @@ -1,2 +1,2 @@
        -a
        +b
         c
        --- /dev/null
        +++ b/src/two.py
        @@ -0,0 +1,2 @@
        +x
        +y
        """
        let sections = ArtifactDiffText.sections(from: raw)
        #expect(sections.map(\.path) == ["src/one.py", "src/two.py"])
        #expect(sections[0].diff.isCreation == false)
        #expect(sections[1].diff.isCreation == true && sections[1].diff.added == 2)
        #expect(ArtifactDiffText.sections(from: "not a diff at all").isEmpty)
        #expect(ArtifactDiffText.sections(from: "--- a/x\n+++ b/x\n").isEmpty, "headers without a hunk")
    }

    // MARK: Files from tools

    private func tool(
        _ name: String,
        _ arguments: JSONValue,
        result: JSONValue?,
        status: ToolActivity.Status = .succeeded,
        id: String = "t1",
        diff: String? = nil,
        at seconds: TimeInterval = 100,
        duration: TimeInterval? = 1
    ) -> TranscriptItem {
        .tool(ToolActivity(
            id: id, name: name, arguments: arguments, result: result, status: status,
            startedAt: Date(timeIntervalSince1970: seconds), duration: duration, inlineDiff: diff
        ))
    }

    private func user(_ id: String, _ text: String, attachments: [MessageAttachment] = [], delivery: UserMessage.Delivery = .sent) -> TranscriptItem {
        .user(UserMessage(id: id, text: text, attachments: attachments, timestamp: Date(timeIntervalSince1970: 50), delivery: delivery))
    }

    private func assistant(_ id: String, _ text: String, streaming: Bool = false) -> TranscriptItem {
        .assistant(AssistantMessage(id: id, text: text, isStreaming: streaming, timestamp: Date(timeIntervalSince1970: 60)))
    }

    @Test("a V4A patch: add, update, delete and move, each with its part of the diff")
    func v4aPatch() {
        let patch = """
        *** Begin Patch
        *** Add File: new.txt
        +hello
        *** Update File: src/old.py
        @@
        -a
        +b
        *** Delete File: gone.py
        *** Move File: before.md -> after.md
        *** End Patch
        """
        let diff = "--- /dev/null\n+++ b/new.txt\n@@ -0,0 +1 @@\n+hello\n--- a/src/old.py\n+++ b/src/old.py\n@@ -1 +1 @@\n-a\n+b\n"
        let set = ArtifactDerivation.derive(items: [
            user("u", "patch it"),
            tool(
                "patch", .object(["mode": .string("patch"), "patch": .string(patch)]),
                result: .object(["success": .bool(true), "diff": .string(diff), "files_modified": .array([
                    .string("/work/new.txt"), .string("/work/src/old.py"), .string("/work/gone.py"), .string("/work/before.md"), .string("/work/after.md"),
                ])])
            ),
        ], cwd: "/work")
        let byPath = Dictionary(uniqueKeysWithValues: set.artifacts.map { ($0.path ?? "", $0) })
        #expect(byPath["/work/new.txt"]?.latest.action == .created)
        #expect(byPath["/work/new.txt"]?.latest.diff?.isCreation == true)
        #expect(byPath["/work/src/old.py"]?.latest.action == .edited)
        #expect(byPath["/work/src/old.py"]?.latest.diff?.removed == 1)
        #expect(byPath["/work/gone.py"]?.latest.action == .deleted)
        #expect(byPath["/work/gone.py"]?.isDeleted == true)
        #expect(byPath["/work/before.md"]?.latest.action == .deleted)
        #expect(byPath["/work/after.md"]?.latest.action == .created)
    }

    @Test("failed, running and unchanged edits are not artifacts; a relative path resolves against the chat folder")
    func toolOutcomes() {
        let ok: JSONValue = .object(["bytes_written": .number(3)])
        let set = ArtifactDerivation.derive(items: [
            user("u", "go"),
            tool("write_file", .object(["path": .string("fail.txt")]), result: .object(["error": .string("denied")]), status: .failed, id: "a"),
            tool("write_file", .object(["path": .string("run.txt")]), result: nil, status: .running, id: "b"),
            tool("patch", .object(["path": .string("same.txt")]), result: .object(["success": .bool(true), "no_change": .bool(true)]), id: "c"),
            tool("write_file", .object(["path": .string("sub/../ok.txt")]), result: ok, id: "d"),
            tool("write_file", .object(["path": .string("~/home.txt")]), result: ok, id: "e"),
        ], cwd: "/work")
        #expect(set.artifacts.map(\.id) == ["path:/work/ok.txt"])
        #expect(set.artifacts[0].latest.action == .wrote)
    }

    @Test("without the chat's folder a relative path cannot be placed, an absolute one can")
    func noFolder() {
        let ok: JSONValue = .object(["bytes_written": .number(3)])
        let set = ArtifactDerivation.derive(items: [
            user("u", "go"),
            tool("write_file", .object(["path": .string("rel.txt")]), result: ok, id: "a"),
            tool("write_file", .object(["path": .string("/abs/file.txt")]), result: ok, id: "b"),
        ], cwd: nil)
        #expect(set.artifacts.map(\.id) == ["path:/abs/file.txt"])
    }

    @Test("macOS's /private/tmp is /tmp: one artifact whichever way the host spells it")
    func privateTmp() {
        let set = ArtifactDerivation.derive(items: [
            user("u", "go"),
            tool("write_file", .object(["path": .string("/tmp/x.txt")]), result: .object(["resolved_path": .string("/private/tmp/x.txt")]), id: "a"),
            assistant("r", "Here: MEDIA:/tmp/x.txt"),
        ], cwd: "/tmp")
        #expect(set.artifacts.count == 1)
        #expect(set.artifacts[0].id == "path:/tmp/x.txt")
        #expect(set.artifacts[0].events.count == 2)
    }

    // MARK: Command output

    private func command(_ command: String, output: String, status: ToolActivity.Status = .succeeded) -> [Artifact] {
        ArtifactDerivation.derive(items: [
            user("u", "run"),
            tool("terminal", .object(["command": .string(command)]), result: .object(["output": .string(output), "exit_code": .number(0)]), status: status),
        ], cwd: "/work").artifacts
    }

    @Test("a command's output names files it wrote; plain listings and mentions do not")
    func outputVerbs() {
        #expect(command("make", output: "wrote: /work/out/chart.png and /work/out/report.csv").map(\.id).sorted()
            == ["path:/work/out/chart.png", "path:/work/out/report.csv"])
        #expect(command("make", output: "Saved to out/plot.svg\nCreated directory out").map(\.id) == ["path:/work/out/plot.svg"])
        #expect(command("ls", output: "src/main.py\nsrc/util.py\nREADME.md").isEmpty)
        #expect(command("cat notes.txt", output: "see /work/other.png for details").isEmpty)
        #expect(command("make", output: "wrote /work/build.log").isEmpty, "a log is noise")
        #expect(command("make", output: "wrote: /work/out/chart.png", status: .failed).isEmpty)
    }

    @Test("a command that redirects into a file made it; quotes, heredoc bodies and stderr redirects do not count")
    func redirects() {
        let ids = { (text: String) in command(text, output: "").map(\.id).sorted() }
        #expect(ids("echo hi > notes.txt") == ["path:/work/notes.txt"])
        #expect(ids("printf 'a,b' >> /work/data/out.csv") == ["path:/work/data/out.csv"])
        #expect(ids("curl -s https://x.dev/a.json -o data.json") == ["path:/work/data.json"])
        #expect(ids("curl --output=dl/file.zip https://x.dev/f") == ["path:/work/dl/file.zip"])
        #expect(ids("make 2>&1 | tee build-out.txt") == ["path:/work/build-out.txt"])
        #expect(ids("echo 'a > b'").isEmpty)
        #expect(ids("make > /dev/null 2>&1").isEmpty)
        #expect(ids("cat > script.py <<'EOF'\nprint(1 > 0)\nx = 1 > 2\nEOF") == ["path:/work/script.py"])
        #expect(ids("python3 -c \"print(1)\" > $OUT").isEmpty)
    }

    @Test("MEDIA tags in a command's output deliver files")
    func outputMedia() {
        let found = command("render", output: "done\nMEDIA:/work/out/plot.png")
        #expect(found.map(\.id) == ["path:/work/out/plot.png"])
        #expect(found[0].kind == .media)
        #expect(found[0].latest.action == .delivered)
    }

    // MARK: Tools that make files

    @Test("a generating tool's result keys: an image address, an audio file with its MEDIA tag, a screenshot")
    func producers() {
        let set = ArtifactDerivation.derive(items: [
            user("u", "make"),
            tool("image_generate", .object([:]), result: .object(["success": .bool(true), "image": .string("https://cdn.example/img/cat.png")]), id: "a"),
            tool(
                "text_to_speech", .object([:]),
                result: .object(["success": .bool(true), "file_path": .string("/work/audio/hi.mp3"), "media_tag": .string("[[audio_as_voice]]\nMEDIA:/work/audio/hi.mp3")]),
                id: "b"
            ),
            tool("browser_vision", .object([:]), result: .string("It shows a login form. Screenshot path: /work/shot.png"), id: "c"),
            tool("read_file", .object(["path": .string("/work/read.txt")]), result: .object(["path": .string("/work/read.txt"), "content": .string("x")]), id: "d"),
            tool("web_extract", .object([:]), result: .object(["path": .string("/work/never.txt")]), id: "e"),
        ], cwd: "/work")
        #expect(Set(set.artifacts.map(\.id)) == ["url:https://cdn.example/img/cat.png", "path:/work/audio/hi.mp3", "path:/work/shot.png"])
        #expect(set.artifacts.allSatisfy { $0.kind == .media })
        #expect(set.artifacts.first { $0.id.hasPrefix("url:") }?.title == "cat.png")
        #expect(set.artifacts.first { $0.id == "path:/work/audio/hi.mp3" }?.events.count == 2, "file_path and media_tag name one file")
    }

    // MARK: Replies

    @Test("MEDIA tags and Markdown images deliver; the same inside a code block or a streaming reply does not")
    func replyMedia() {
        let text = """
        Here it is: MEDIA:/work/a.png

        ![chart](https://cdn.example/chart.png) and ![local](./pics/b.jpg) and ![inline](data:image/png;base64,AAAA)

        ```text
        MEDIA:/work/in-code.png
        ```
        """
        let set = ArtifactDerivation.derive(items: [user("u", "show"), assistant("r", text), assistant("s", "MEDIA:/work/streaming.png", streaming: true)], cwd: "/work")
        #expect(Set(set.artifacts.map(\.id)) == ["path:/work/a.png", "url:https://cdn.example/chart.png", "path:/work/pics/b.jpg"])
    }

    @Test("code blocks: language, size and shell thresholds")
    func codeThresholds() {
        func derive(_ language: String, lines: Int, width: Int = 10) -> [Artifact] {
            let body = (0..<lines).map { "line \($0) " + String(repeating: "x", count: width) }.joined(separator: "\n")
            return ArtifactDerivation.derive(items: [user("u", "code"), assistant("r", "```\(language)\n\(body)\n```")], cwd: "/work").artifacts
        }
        #expect(derive("python", lines: 14).isEmpty)
        #expect(derive("python", lines: 15).count == 1)
        #expect(derive("python", lines: 3, width: 800).count == 1, "long lines count by characters")
        #expect(derive("bash", lines: 24).isEmpty)
        #expect(derive("bash", lines: 25).count == 1)
        #expect(derive("text", lines: 60).isEmpty)
        #expect(derive("", lines: 60).isEmpty)
        #expect(derive("diff", lines: 60).isEmpty)
        #expect(derive("mermaid", lines: 60).isEmpty)
        #expect(derive("python", lines: 15)[0].title == "Python code")
        #expect(derive("python", lines: 15)[0].language == "python")
        #expect(derive("js", lines: 15)[0].language == "javascript")
    }

    @Test("html and svg blocks are pages; their thresholds")
    func pageThresholds() {
        func derive(_ language: String, _ source: String) -> [Artifact] {
            ArtifactDerivation.derive(items: [user("u", "page"), assistant("r", "```\(language)\n\(source)\n```")], cwd: "/work").artifacts
        }
        let document = "<!doctype html><html><head><title>Clock</title></head><body>" + String(repeating: "<p>tick</p>", count: 12) + "</body></html>"
        #expect(derive("html", document).first?.title == "Clock")
        #expect(derive("html", document).first?.kind == .page)
        #expect(derive("html", "<html><body>hi</body></html>").isEmpty, "a tiny document")
        #expect(derive("html", "<p>hi</p>").isEmpty)
        #expect(derive("html", "<div>" + String(repeating: "<span>x</span>", count: 40) + "</div>").first?.title == "Untitled page")
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\">" + String(repeating: "<rect width=\"1\" height=\"1\"/>", count: 10) + "</svg>"
        #expect(derive("svg", svg).first?.language == "svg")
        #expect(derive("xml", svg).first?.language == "svg", "an unlabelled-by-name svg")
        #expect(derive("svg", "<svg/>").isEmpty)
    }

    @Test("titles: a filename comment or declared name merges versions, a generic one does not")
    func codeIdentity() {
        func block(_ first: String, extra: Int = 0) -> String {
            "```python\n" + first + "\n" + (0..<(16 + extra)).map { "x\($0) = \($0)" }.joined(separator: "\n") + "\n```"
        }
        let set = ArtifactDerivation.derive(items: [
            user("u1", "one"), assistant("r1", block("# server.py")),
            user("u2", "two"), assistant("r2", block("# server.py", extra: 3)),
            user("u3", "three"), assistant("r3", block("def helper(a):")),
            user("u4", "four"), assistant("r4", block("print('a')")), assistant("r5", block("print('b')")),
        ], cwd: "/work")
        let server = set.artifacts.first { $0.title == "server.py" }
        #expect(server?.versions.count == 2)
        #expect(server?.versions.map(\.turn) == [1, 2])
        #expect(set.artifacts.first { $0.title == "helper" }?.versions.count == 1)
        #expect(set.artifacts.filter { $0.title == "Python code" }.count == 2, "each unnamed block is its own artifact")
        #expect(CodeArtifactPolicy.filenameComment(in: "/* main.rs */\nfn main() {}") == "main.rs")
        #expect(CodeArtifactPolicy.filenameComment(in: "<!-- index.html -->\n<p/>") == "index.html")
        #expect(CodeArtifactPolicy.filenameComment(in: "# Usage: run it\nx = 1") == nil)
        #expect(CodeArtifactPolicy.declaredName(in: "import os\n\npublic final class Cache<T> {\n}") == "Cache")
        #expect(CodeArtifactPolicy.declaredName(in: "pub async fn serve() {}") == "serve")
    }

    // MARK: Canvases

    private func page(_ title: String, _ revision: Int) -> String {
        "```html\n<!doctype html><html><head><title>\(title)</title></head><body><h1>\(title)</h1>"
            + String(repeating: "<p>rev \(revision)</p>", count: 15) + "</body></html>\n```"
    }

    @Test("a page revised across turns is one canvas with a version per text, oldest first, named by its title")
    func canvasVersions() throws {
        let set = ArtifactDerivation.derive(items: [
            user("u1", "make a clock"), assistant("r1", page("Clock", 1)),
            user("u2", "bigger"), assistant("r2", page("Clock", 2)),
            user("u3", "different page"), assistant("r3", page("Weather", 1)),
            user("u4", "bigger again"), assistant("r4", page("Clock", 3)), assistant("r5", page("Clock", 3)),
        ], cwd: "/work")
        let canvases = set.canvases
        #expect(canvases.count == 2)
        let clock = try #require(canvases.first { $0.title == "Clock" })
        #expect(clock.kind == .html)
        #expect(clock.versions.count == 3, "the same text repeated in a later reply is not a new version")
        #expect(clock.versions.map(\.anchor) == ["r1", "r2", "r4"], "each version knows the reply it was written in")
        #expect(clock.versions.allSatisfy { $0.source.contains("<h1>Clock</h1>") })
        #expect(clock.versions[0].source.contains("rev 1") && clock.versions[2].source.contains("rev 3"))
        #expect(try #require(canvases.first { $0.title == "Weather" }).versions.count == 1)
    }

    @Test("any block of the chat finds its canvas, however the fence or its white space was written; a stranger does not")
    func canvasLookup() throws {
        let set = ArtifactDerivation.derive(items: [
            user("u1", "a"), assistant("r1", page("Clock", 1)),
            user("u2", "b"), assistant("r2", page("Clock", 2)),
        ], cwd: "/work")
        let second = "\n<!doctype html><html><head><title>Clock</title></head><body><h1>Clock</h1>"
            + String(repeating: "<p>rev 2</p>", count: 15) + "</body></html>\r\n\n"
        let found = try #require(set.canvas(kind: .html, source: second))
        #expect(found.versions.count == 2)
        #expect(found.index(ofSource: second) == 1)
        #expect(set.canvas(kind: .html, source: "<h1>Clock</h1>") == nil)
        #expect(set.canvas(kind: .svg, source: second) == nil)
    }

    @Test("pages with no name of their own are separate canvases, titled by their heading when they have one")
    func canvasNaming() {
        let body = String(repeating: "<p>text</p>", count: 40)
        let set = ArtifactDerivation.derive(items: [
            user("u1", "a"), assistant("r1", "```html\n<h2>Overview</h2>\(body)\n```"),
            user("u2", "b"), assistant("r2", "```html\n<div>\(body)</div>\n```"),
            user("u3", "c"), assistant("r3", "```html\n<div>\(body)<b>2</b></div>\n```"),
        ], cwd: "/work")
        #expect(set.canvases.map(\.title).sorted() == ["Overview", "Untitled page", "Untitled page"])
        #expect(set.canvases.allSatisfy { $0.versions.count == 1 })
    }

    // MARK: Attachments

    @Test("what the user sent: pictures and files, relative references resolved, a failed send left out")
    func attachments() {
        let set = ArtifactDerivation.derive(items: [
            user("u1", "look at these\nsecond line", attachments: [
                MessageAttachment(kind: .image, path: "/work/.hermes/images/photo.png", name: "photo.png"),
                MessageAttachment(kind: .file, path: "attachments/spec.pdf", name: "spec.pdf"),
            ]),
            user("u2", "again", attachments: [MessageAttachment(kind: .file, path: "/work/never.txt", name: "never.txt")], delivery: .failed("offline")),
            user("u3", "", attachments: [MessageAttachment(kind: .file, path: "/work/only-file.txt", name: "only-file.txt")]),
        ], cwd: "/work")
        #expect(Set(set.artifacts.map(\.id)) == ["path:/work/.hermes/images/photo.png", "path:/work/attachments/spec.pdf", "path:/work/only-file.txt"])
        #expect(set.artifacts.allSatisfy { $0.kind == .attachment && $0.latest.action == .attached })
        #expect(set.turns[1]?.title == "look at these")
        #expect(set.turns[3]?.title == "only-file.txt")
    }

    @Test("a file the user attached and the agent then edited is one file artifact")
    func attachedThenEdited() {
        let set = ArtifactDerivation.derive(items: [
            user("u1", "fix this", attachments: [MessageAttachment(kind: .file, path: "/work/a.py", name: "a.py")]),
            tool("patch", .object(["path": .string("/work/a.py")]), result: .object(["success": .bool(true)])),
        ], cwd: "/work")
        #expect(set.artifacts.count == 1)
        #expect(set.artifacts[0].kind == .file)
        #expect(summary(set.artifacts[0]) == ["attached@1", "edited@1"])
    }

    // MARK: Freshness

    @Test("freshness: current, changed since, missing, deleted")
    func freshness() {
        let written = Date(timeIntervalSince1970: 1000)
        func artifact(_ action: ArtifactAction) -> Artifact {
            Artifact(
                id: "path:/work/a.txt", kind: .file, title: "a.txt", location: .path("/work/a.txt"),
                events: [ArtifactEvent(id: "e", action: action, turn: 1, itemID: "t", date: written, duration: 10)]
            )
        }
        func entry(modified: Date?) -> FileEntry { FileEntry(name: "a.txt", path: "/work/a.txt", isDirectory: false, size: 3, modified: modified) }
        #expect(ArtifactFreshness.evaluate(artifact(.created), entry: entry(modified: written.addingTimeInterval(8))) == .current)
        #expect(ArtifactFreshness.evaluate(artifact(.created), entry: entry(modified: written.addingTimeInterval(10 + ArtifactFreshness.tolerance))) == .current)
        #expect(ArtifactFreshness.evaluate(artifact(.created), entry: entry(modified: written.addingTimeInterval(10 + ArtifactFreshness.tolerance + 1))) == .changed)
        #expect(ArtifactFreshness.evaluate(artifact(.created), entry: entry(modified: nil)) == .current)
        #expect(ArtifactFreshness.evaluate(artifact(.created), entry: nil) == .missing)
        #expect(ArtifactFreshness.evaluate(artifact(.deleted), entry: nil) == .deleted)
        #expect(ArtifactFreshness.evaluate(artifact(.deleted), entry: entry(modified: written)) == .changed)
    }
}

/// The two places a diff reaches the app from, end to end: live (`tool.complete`'s `inline_diff`) and stored
/// (`display_metadata.tool_result_metadata.inline_diff` of the tool row).
@Suite("Artifacts – where the diff comes from")
struct ArtifactDiffPlumbingTests {
    @Test("a stored write_file row carries its diff to the tool item; a read_file row has none")
    func storedRows() throws {
        let transcript = ChatTranscript(history: try Fixture.rawMessages("artifacts-session-messages.json"))
        let tools = transcript.items.compactMap { item -> ToolActivity? in if case let .tool(tool) = item { tool } else { nil } }
        let write = try #require(tools.first { $0.name == "write_file" })
        #expect(write.inlineDiff?.contains("@@ -0,0 +1,13 @@") == true)
        #expect(tools.first { $0.name == "read_file" }?.inlineDiff == nil)
        #expect(tools.first { $0.name == "terminal" }?.inlineDiff == nil)
    }

    @Test("a live tool.complete carries inline_diff to the tool item, an empty one is none")
    func liveCompletion() throws {
        var transcript = ChatTranscript()
        transcript.appendLocalUserMessage(id: "local-1", text: "go", attachments: [], at: Date(timeIntervalSince1970: 1))
        var seen = false
        for frame in try Fixture.frames("artifacts-live-build.jsonl") {
            guard case let .event(event) = frame else { continue }
            if case let .toolComplete(completion) = event.kind, completion.name == "write_file" { seen = seen || completion.inlineDiff != nil }
            transcript.apply(event, at: Date(timeIntervalSince1970: 2))
        }
        #expect(seen)
        let diffs = transcript.items.compactMap { item -> String? in if case let .tool(tool) = item { tool.inlineDiff } else { nil } }
        #expect(diffs.count == 4, "three write_file calls and the patch")
        let empty = try GatewayFrame.decode(line: #"{"jsonrpc":"2.0","method":"event","params":{"type":"tool.complete","session_id":"s","payload":{"tool_id":"t","name":"write_file","inline_diff":""}}}"#)
        guard case let .event(event) = empty, case let .toolComplete(completion) = event.kind else { return fail("tool.complete expected") }
        #expect(completion.inlineDiff == nil)
    }
}
// swiftlint:enable line_length
