import Foundation
import HermesCore
import Testing
@testable import HermesChat

@Suite("Files a tool call names")
struct ToolFilesTests {
    private func activity(
        _ name: String, args: [String: JSONValue] = [:], status: ToolActivity.Status = .succeeded
    ) -> ToolActivity {
        ToolActivity(id: "tool-\(name)", name: name, context: nil, arguments: .object(args), status: status)
    }

    @Test("an edit names its file as a change, a read as a plain file")
    func singleFiles() {
        #expect(ToolPresentation.files(of: activity("write_file", args: ["path": .string("src/new.py")]))
            == [ToolFile(path: "src/new.py", isChange: true)])
        #expect(ToolPresentation.files(of: activity("patch", args: ["path": .string("/work/a.swift")]))
            == [ToolFile(path: "/work/a.swift", isChange: true)])
        #expect(ToolPresentation.files(of: activity("read_file", args: ["path": .string("README.md")]))
            == [ToolFile(path: "README.md")])
    }

    @Test("searching and listing name a folder, the chat's own when there is no path")
    func folders() {
        #expect(ToolPresentation.files(of: activity("search_files", args: ["path": .string("src")]))
            == [ToolFile(path: "src", isFolder: true)])
        #expect(ToolPresentation.files(of: activity("search_files", args: ["pattern": .string("x")]))
            == [ToolFile(path: ".", isFolder: true)])
    }

    @Test("a V4A patch names every file it adds, updates or moves to, and not the ones it deletes")
    func v4a() {
        let patch = """
        *** Begin Patch
        *** Update File: src/a.py
        @@ hint @@
        -old
        +new
        *** Add File: docs/b.md
        +text
        *** Delete File: old.txt
        *** Move File: x.py -> lib/x.py
        *** End Patch
        """
        let files = ToolPresentation.files(of: activity("patch", args: ["mode": .string("patch"), "patch": .string(patch)]))
        #expect(files.map(\.path) == ["src/a.py", "docs/b.md", "lib/x.py"])
        #expect(files.allSatisfy { $0.isChange && !$0.isFolder })
    }

    @Test("a failed edit changed nothing, a failed read still names its file; other tools name nothing")
    func failuresAndOthers() {
        #expect(ToolPresentation.files(of: activity("write_file", args: ["path": .string("a.py")], status: .failed)).isEmpty)
        #expect(ToolPresentation.files(of: activity("read_file", args: ["path": .string("a.py")], status: .failed)).count == 1)
        #expect(ToolPresentation.files(of: activity("terminal", args: ["command": .string("cat a.py")])).isEmpty)
        #expect(ToolPresentation.files(of: activity("write_file", args: [:])).isEmpty)
    }

    @Test("the same file named twice is listed once")
    func duplicates() {
        let patch = "*** Update File: a.py\n*** Update File: a.py"
        let files = ToolPresentation.files(of: activity("patch", args: ["path": .string("a.py"), "patch": .string(patch)]))
        #expect(files.map(\.path) == ["a.py"])
    }
}
