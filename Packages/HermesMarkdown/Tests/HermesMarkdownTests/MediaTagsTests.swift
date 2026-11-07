import Testing
import HermesMarkdown

@Suite("MediaTags")
struct MediaTagsTests {
    @Test("a tag on its own line")
    func ownLine() {
        #expect(MediaTags.parts(in: "MEDIA:/tmp/report.pdf") == [.media("/tmp/report.pdf")])
        #expect(MediaTags.parts(in: "MEDIA: /tmp/report.pdf") == [.media("/tmp/report.pdf")])
        #expect(MediaTags.parts(in: "Here you go:\nMEDIA:/tmp/a.png\nenjoy") == [
            .text("Here you go:"), .media("/tmp/a.png"), .text("enjoy"),
        ])
    }

    @Test("several tags")
    func several() {
        #expect(MediaTags.paths(in: "MEDIA:/tmp/a.png\nMEDIA:/tmp/b.pdf") == ["/tmp/a.png", "/tmp/b.pdf"])
        #expect(MediaTags.paths(in: "MEDIA:/tmp/a.png MEDIA:/tmp/b.pdf") == ["/tmp/a.png", "/tmp/b.pdf"])
    }

    @Test("inline in prose, with sentence punctuation")
    func inline() {
        #expect(MediaTags.parts(in: "open MEDIA:/tmp/a.pdf.") == [.text("open"), .media("/tmp/a.pdf"), .text(".")])
        #expect(MediaTags.paths(in: "MEDIA:/tmp/report.pdf!") == ["/tmp/report.pdf"])
        #expect(MediaTags.paths(in: "See MEDIA:/tmp/x.csv, then reply") == ["/tmp/x.csv"])
    }

    @Test("quoted paths keep spaces and punctuation")
    func quoted() {
        #expect(MediaTags.paths(in: #"MEDIA:"/tmp/generated/demo clip.mp4""#) == ["/tmp/generated/demo clip.mp4"])
        #expect(MediaTags.paths(in: "MEDIA:'/tmp/stop!.md'") == ["/tmp/stop!.md"])
        #expect(MediaTags.paths(in: "`MEDIA:/Users/a/report.md` followed by prose") == ["/Users/a/report.md"])
        #expect(MediaTags.paths(in: "MEDIA:`/tmp/a b.md`") == ["/tmp/a b.md"])
    }

    @Test("unquoted paths with spaces end at a known extension")
    func spaces() {
        #expect(MediaTags.paths(in: "MEDIA:/tmp/AI Brain/report.pdf") == ["/tmp/AI Brain/report.pdf"])
        #expect(MediaTags.paths(in: "Here you go: MEDIA:/tmp/My Report.docx — enjoy") == ["/tmp/My Report.docx"])
        #expect(MediaTags.paths(in: #"MEDIA:C:\Users\Morten\My Report.docx"#) == [#"C:\Users\Morten\My Report.docx"#])
        #expect(MediaTags.paths(in: "MEDIA:~/Documents/Q3 plan.xlsx") == ["~/Documents/Q3 plan.xlsx"])
    }

    @Test("markdown emphasis around a tag")
    func emphasis() {
        #expect(MediaTags.parts(in: "Finished rendering. **MEDIA: /tmp/generated/demo.mp4**") == [
            .text("Finished rendering."), .media("/tmp/generated/demo.mp4"),
        ])
    }

    @Test("relative paths and unknown extensions")
    func bare() {
        #expect(MediaTags.paths(in: "MEDIA:report.md prose") == ["report.md"])
        #expect(MediaTags.paths(in: "MEDIA:/tmp/file.unknown prose") == ["/tmp/file.unknown"])
        #expect(MediaTags.paths(in: "MEDIA:../a.png") == ["../a.png"])
    }

    @Test("degenerate values are prose")
    func degenerate() {
        #expect(MediaTags.parts(in: "MEDIA:...") == nil)
        #expect(MediaTags.parts(in: "MEDIA:download") == nil)
        #expect(MediaTags.parts(in: "MEDIA:") == nil)
        #expect(MediaTags.parts(in: "the MEDIA: tag is used for files") == nil)
        #expect(MediaTags.parts(in: "no tag here") == nil)
        #expect(MediaTags.parts(in: "XMEDIA:/tmp/a.png") == nil)
    }

    @Test("a partial tag while streaming is a (changing) path, never a crash")
    func streaming() {
        let full = "ready\nMEDIA:/tmp/AI Brain/report.pdf\nall done"
        for end in full.indices {
            _ = MediaTags.parts(in: String(full[..<end]))
        }
        #expect(MediaTags.paths(in: "ready\nMEDIA:/tmp/AI") == ["/tmp/AI"])
    }
}
