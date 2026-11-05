import Foundation
import HermesCore
import Testing
@testable import HermesChat
#if canImport(AppKit)
import AppKit
#endif

@Suite("ToolPresentation")
struct ToolPresentationTests {
    private func activity(
        _ name: String,
        args: [String: JSONValue] = [:],
        context: String? = nil,
        status: ToolActivity.Status = .succeeded
    ) -> ToolActivity {
        ToolActivity(id: "tool-\(name)", name: name, context: context, arguments: .object(args), status: status)
    }

    @Test("terminal title follows status: Running / Ran / failed")
    func terminalTitles() {
        let args: [String: JSONValue] = ["command": .string("echo hi")]
        #expect(ToolPresentation.describe(activity("terminal", args: args, status: .running)).title == "Running echo hi")
        #expect(ToolPresentation.describe(activity("terminal", args: args, status: .succeeded)).title == "Ran echo hi")
        #expect(ToolPresentation.describe(activity("terminal", args: args, status: .failed)).title == "Ran echo hi failed")
    }

    @Test("category, symbol and detail per tool", arguments: [
        ("terminal", ["command": "ls -la /tmp"], ToolCategory.run, "terminal", "ls -la /tmp", "Ran ls -la /tmp"),
        (
            "read_file", ["path": "/Users/x/proj/main.swift"], .explore, "doc.text.magnifyingglass",
            "/Users/x/proj/main.swift", "Explored main.swift"
        ),
        ("search_files", ["query": "TODO"], .explore, "doc.text.magnifyingglass", "TODO", "Explored TODO"),
        ("patch", ["path": "/a/b/c.ts"], .edit, "pencil", "/a/b/c.ts", "Edited c.ts"),
        ("write_file", ["path": "/a/notes.md"], .edit, "pencil", "/a/notes.md", "Edited notes.md"),
        ("web_search", ["query": "swift concurrency"], .search, "globe", "swift concurrency", "Searched “swift concurrency”"),
        ("web_extract", ["urls": "https://www.example.com/docs"], .read, "globe", "https://www.example.com/docs", "Read example.com"),
        ("browser_navigate", ["url": "https://news.ycombinator.com/"], .browse, "safari", "https://news.ycombinator.com/", "Opened news.ycombinator.com"),
        ("browser_click", [:], .interact, "hand.tap", "", "Performed browser click"),
        ("vision_analyze", ["question": "What is this?"], .analyze, "eye", "What is this?", "Analyzed What is this?"),
        ("delegate_task", ["goal": "Audit the repo"], .delegate, "person.2", "Audit the repo", "Delegated Audit the repo"),
        ("memory", [:], .other, "brain", "", "Used memory"),
        ("tool_search", [:], .other, "wrench.and.screwdriver", "", "Used tool search"),
    ] as [(String, [String: String], ToolCategory, String, String, String)])
    func perTool(name: String, args: [String: String], category: ToolCategory, symbol: String, detail: String, title: String) {
        var json: [String: JSONValue] = [:]
        for (key, value) in args {
            json[key] = key == "urls" ? .array([.string(value)]) : .string(value)
        }
        let description = ToolPresentation.describe(activity(name, args: json))
        #expect(description.category == category)
        #expect(description.symbol == symbol)
        #expect(description.detail == (detail.isEmpty ? nil : detail))
        #expect(description.title == title)
    }

    @Test("context is the fallback when arguments have no recognizable field")
    func contextFallback() {
        let description = ToolPresentation.describe(activity("vision_analyze", context: "Describe the image in exactly 5 words."))
        #expect(description.title == "Analyzed Describe the image in exactly 5 words.")
        #expect(description.detail == "Describe the image in exactly 5 words.")
    }

    @Test("long multi-line commands are shortened to one line in the title but kept in the detail")
    func longCommand() {
        let command = "python3 - <<'EOF'\nprint(1)\nEOF"
        let description = ToolPresentation.describe(activity("terminal", args: ["command": .string(command)]))
        #expect(description.title == "Ran python3 - <<'EOF'")
        #expect(description.detail == command)
        let long = String(repeating: "x", count: 200)
        let truncated = ToolPresentation.describe(activity("terminal", args: ["command": .string(long)]))
        #expect(truncated.title.count == "Ran ".count + 72)
        #expect(truncated.title.hasSuffix("…"))
    }

    @Test("execute_code has a fixed title")
    func executeCode() {
        let args: [String: JSONValue] = ["code": .string("print(1)")]
        #expect(ToolPresentation.describe(activity("execute_code", args: args, status: .running)).title == "Running code")
        #expect(ToolPresentation.describe(activity("execute_code", args: args)).title == "Ran code")
    }

    @Test("every symbol used exists in SF Symbols")
    func symbolsExist() {
        #if canImport(AppKit)
        let names = Set(ToolCategory.allCases.map(\.symbol)).union(["globe", "brain", "curlybraces"])
        for name in names {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "missing SF Symbol \(name)")
        }
        #endif
    }

    // MARK: summaries

    @Test("summary groups by category in Desktop order and counts commands/files")
    func summary() {
        let tools = [
            activity("terminal", args: ["command": .string("a")]),
            activity("read_file", args: ["path": .string("/x/1")]),
            activity("terminal", args: ["command": .string("b")]),
            activity("read_file", args: ["path": .string("/x/2")]),
            activity("search_files", args: ["query": .string("q")]),
        ]
        #expect(ToolPresentation.summarize(tools) == "Explored 3 files, ran 2 commands")
    }

    @Test("a single settled command is counted, a single file is named")
    func singleClause() {
        #expect(ToolPresentation.summarize([activity("terminal", args: ["command": .string("ls")])]) == "Ran 1 command")
        #expect(ToolPresentation.summarize([activity("patch", args: ["path": .string("/a/b.ts")])]) == "Edited b.ts")
    }

    @Test("failures append a count clause")
    func failures() {
        let one = ToolPresentation.summarize([
            activity("terminal", args: ["command": .string("a")]),
            activity("terminal", args: ["command": .string("b")], status: .failed),
        ])
        #expect(one == "Ran 2 commands, 1 tool call failed")
        let two = ToolPresentation.summarize([
            activity("web_search", status: .failed), activity("web_search", status: .failed),
        ])
        #expect(two == "Searched 2 queries, 2 tool calls failed")
    }

    @Test("a running tool narrates its category in the present tense with its target")
    func liveSummary() {
        let tools = [
            activity("read_file", args: ["path": .string("/x/a.swift")]),
            activity("terminal", args: ["command": .string("make test")], status: .running),
        ]
        #expect(ToolPresentation.summarize(tools) == "Explored a.swift, running make test")
    }

    @Test("web_extract counts its URLs, not its calls")
    func webExtractUnits() {
        let call = activity("web_extract", args: ["urls": .array([.string("https://a.com"), .string("https://b.com"), .string("https://c.com")])])
        #expect(ToolPresentation.summarize([call]) == "Read 3 pages")
    }

    @Test("browser actions are counted as actions, never named")
    func interactions() {
        #expect(ToolPresentation.summarize([activity("browser_click")]) == "Performed 1 browser action")
        #expect(ToolPresentation.summarize([activity("browser_click"), activity("browser_type")]) == "Performed 2 browser actions")
    }

    @Test("empty run summarizes to an empty string")
    func empty() {
        #expect(ToolPresentation.summarize([]).isEmpty)
    }

    @Test("category routing")
    func routing() {
        #expect(ToolPresentation.category(of: "edit_file") == .edit)
        #expect(ToolPresentation.category(of: "browser_snapshot") == .interact)
        #expect(ToolPresentation.category(of: "browser_navigate") == .browse)
        #expect(ToolPresentation.category(of: "session_search_recall") == .search)
        #expect(ToolPresentation.category(of: "mystery") == .other)
        #expect(ToolPresentation.presentVerb(forToolNamed: "patch") == "Editing")
    }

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
private func NSImageSymbolExists(_ name: String) -> Bool {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
}
#endif
