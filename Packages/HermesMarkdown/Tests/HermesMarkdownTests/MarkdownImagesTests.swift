import Testing
@testable import HermesMarkdown

@Suite("MarkdownImages")
struct MarkdownImagesTests {
    @Test("an image of an absolute host path is the file; the prose around it stays text")
    func absolute() {
        #expect(MarkdownImages.parts(in: "![spin](/tmp/spin.gif)") == [.media("/tmp/spin.gif")])
        #expect(MarkdownImages.parts(in: "Look:\n![](/tmp/a.png)\nDone.") == [.text("Look:"), .media("/tmp/a.png"), .text("Done.")])
        let tilde = MarkdownImages.parts(in: "before ![a](~/shots/b.webp) after")
        #expect(tilde == [.text("before"), .media("~/shots/b.webp"), .text("after")])
    }

    @Test("several images, a title, angle brackets, percent escapes and file URLs")
    func forms() {
        #expect(MarkdownImages.paths(in: "![a](/tmp/a.gif) ![b](/tmp/b.png)") == ["/tmp/a.gif", "/tmp/b.png"])
        #expect(MarkdownImages.paths(in: #"![a](/tmp/a.gif "A title")"#) == ["/tmp/a.gif"])
        #expect(MarkdownImages.paths(in: "![a](</tmp/my shot.png>)") == ["/tmp/my shot.png"])
        #expect(MarkdownImages.paths(in: "![a](/tmp/my%20shot.png)") == ["/tmp/my shot.png"])
        #expect(MarkdownImages.paths(in: "![a](file:///tmp/c.jpeg)") == ["/tmp/c.jpeg"])
        #expect(MarkdownImages.paths(in: "![a](/tmp/D.GIF)") == ["/tmp/D.GIF"])
    }

    @Test("web addresses, data URLs, relative paths, other files, links and unfinished images are not the host's pictures")
    func notHost() {
        #expect(MarkdownImages.parts(in: "![a](https://example.com/a.gif)") == nil)
        #expect(MarkdownImages.parts(in: "![a](data:image/png;base64,AAAA)") == nil)
        #expect(MarkdownImages.parts(in: "![a](chart.png)") == nil)
        #expect(MarkdownImages.parts(in: "![a](/tmp/report.pdf)") == nil)
        #expect(MarkdownImages.parts(in: "[a](/tmp/a.png)") == nil)
        #expect(MarkdownImages.parts(in: "![a](/tmp/a.png") == nil)
        #expect(MarkdownImages.parts(in: "![a /tmp/a.png") == nil)
        #expect(MarkdownImages.parts(in: "plain text") == nil)
    }

    @Test("a web image next to a host image: only the host's is a file")
    func mixed() {
        #expect(MarkdownImages.parts(in: "![w](https://x.test/w.png) ![h](/tmp/h.png)") == [
            .text("![w](https://x.test/w.png)"), .media("/tmp/h.png"),
        ])
    }
}
