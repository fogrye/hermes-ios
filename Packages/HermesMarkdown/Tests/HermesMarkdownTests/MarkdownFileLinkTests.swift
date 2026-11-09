import Foundation
import SwiftUI
import Testing
@testable import HermesMarkdownUI

@Suite("File links in inline code")
struct MarkdownFileLinkTests {
    private let font = Font.system(.body, design: .monospaced)

    /// Resolves `src/…` and `README.md` the way a chat in `/work/app` would.
    private var links: MarkdownFileLinks {
        MarkdownFileLinks(
            identity: "/work/app",
            resolve: { text in
                if text == "README.md" { return MarkdownFileTarget(path: "/work/app/README.md") }
                if text.hasPrefix("src/") { return MarkdownFileTarget(path: "/work/app/" + text, line: 7) }
                return nil
            },
            open: { _, _ in }
        )
    }

    private func targets(_ source: String, files: MarkdownFileLinks?) -> [MarkdownFileTarget] {
        InlineRenderer.render(source, codeFont: font, files: files).runs.compactMap { $0[InlineFileAttribute.self] }
    }

    @Test("a code span the host calls a file is tagged with its target, other code is left alone")
    func tagging() {
        let found = targets("Edit `src/main.py`, then `x = 1` and `README.md`.", files: links)
        #expect(found == [MarkdownFileTarget(path: "/work/app/src/main.py", line: 7), MarkdownFileTarget(path: "/work/app/README.md")])
    }

    @Test("without a resolver nothing is tagged")
    func noResolver() {
        #expect(targets("`src/main.py`", files: nil).isEmpty)
    }

    @Test("prose that looks like a path and the label of a Markdown link are not tagged")
    func notCode() {
        #expect(targets("see src/main.py", files: links).isEmpty)
        #expect(targets("[`src/main.py`](https://example.com)", files: links).isEmpty)
    }

    @Test("a tagged span keeps its text and code styling")
    func text() {
        let attributed = InlineRenderer.render("open `src/a.py` now", codeFont: font, files: links)
        #expect(String(attributed.characters) == "open src/a.py now")
        let run = attributed.runs.first { $0[InlineFileAttribute.self] != nil }
        #expect(run?.foregroundColor == .accentColor)
        #expect(run?.backgroundColor != nil)
    }

    @Test("two values are equal when their identity and message are")
    func equality() {
        #expect(links == MarkdownFileLinks(identity: "/work/app", resolve: { _ in nil }, open: { _, _ in }))
        #expect(links != MarkdownFileLinks(identity: "/work/other", resolve: { _ in nil }, open: { _, _ in }))
        var inReply = links
        inReply.source = "row-4"
        #expect(inReply != links)
    }

    @MainActor
    @Test("a tap tells the action which message the text was drawn in")
    func tapCarriesTheMessage() {
        var tapped: [(String, String?)] = []
        var links = MarkdownFileLinks(
            identity: "/work/app", resolve: { _ in nil }, open: { target, source in tapped.append((target.path, source)) }
        )
        links.open(MarkdownFileTarget(path: "/a"))
        links.source = "row-9"
        links.open(MarkdownFileTarget(path: "/b"))
        #expect(tapped.map(\.0) == ["/a", "/b"] && tapped.map(\.1) == [nil, "row-9"])
    }
}
