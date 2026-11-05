import Foundation
import HermesCore
import Testing
@testable import HermesChat

@Suite("Parser and presentation – review fixes")
struct ReviewFixesTests {
    private func activity(_ name: String, args: [String: JSONValue] = [:], status: ToolActivity.Status = .succeeded) -> ToolActivity {
        ToolActivity(id: "tool-\(name)", name: name, arguments: .object(args), status: status)
    }

    // MARK: parser (#11)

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

    // MARK: classification (#12)

    @Test("ok / status flags and the narrow text rule", arguments: [
        (JSONValue.object(["ok": .bool(false)]), ToolActivity.Status.failed),
        (.object(["ok": .bool(true), "error": .string("stale")]), .succeeded),
        (.object(["status": .string("error"), "message": .string("x")]), .failed),
        (.object(["status": .string("ok")]), .succeeded),
        (.string("Error: file not found"), .failed),
        (.string("Error handling in Swift is covered below"), .succeeded),
        (.string("Errors are values"), .succeeded),
    ])
    func classification(result: JSONValue, expected: ToolActivity.Status) {
        #expect(ToolResultClassifier.status(for: result) == expected)
    }

    // MARK: summaries (#12)

    @Test("caller-provided live narrates the last call even when nothing is pending")
    func liveBetweenCalls() {
        let tools = [activity("read_file", args: ["path": .string("/x/a.swift")])]
        #expect(ToolPresentation.summarize(tools, live: false) == "Explored a.swift")
        #expect(ToolPresentation.summarize(tools, live: true) == "Exploring a.swift")
        #expect(ToolPresentation.summarize(tools) == "Explored a.swift")
    }

    @Test("skill_view reads as loading / loaded skill")
    func skillView() {
        let loaded = activity("skill_view", args: ["name": .string("deploy")])
        #expect(ToolPresentation.describe(loaded).title == "Loaded skill deploy")
        var running = loaded
        running.status = .running
        #expect(ToolPresentation.describe(running).title == "Loading skill deploy")
        let summary = ToolPresentation.summarize([loaded, activity("terminal", args: ["command": .string("ls")])])
        #expect(summary == "Loaded skill deploy, ran 1 command")
        #expect(ToolPresentation.presentVerb(forToolNamed: "skill_view") == "Loading")
        #if canImport(AppKit)
        #expect(NSImageSymbolExists("book"))
        #endif
    }
}

#if canImport(AppKit)
import AppKit

private func NSImageSymbolExists(_ name: String) -> Bool {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
}
#endif
