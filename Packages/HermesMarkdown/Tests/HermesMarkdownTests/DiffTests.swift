import Testing
import HermesMarkdown

private func kinds(_ code: String) -> [CodeToken.Kind] { DiffParser.lines(code).map(\.kind) }

@Suite("Diff – classification")
struct DiffTests {
    @Test("a git diff: headers are meta, +/- lines are inserted/deleted, context is plain")
    func gitDiff() {
        let code = """
        diff --git a/f.txt b/f.txt
        index 1234567..89abcde 100644
        --- a/f.txt
        +++ b/f.txt
        @@ -1,3 +1,3 @@ func
         context
        -old
        +new
        \\ No newline at end of file
        """
        #expect(kinds(code) == [.meta, .meta, .meta, .meta, .meta, .plain, .deleted, .inserted, .meta])
        #expect(DiffParser.lines(code)[5] == DiffLine(kind: .plain, text: " context"))
        #expect(DiffParser.lines(code)[6] == DiffLine(kind: .deleted, text: "-old"))
        #expect(DiffParser.lines(code)[7] == DiffLine(kind: .inserted, text: "+new"))
    }

    @Test("tokens classify whole lines and keep the newline out of them")
    func tokens() {
        let t = codeTokens("+a\n-b\n c", "diff")
        #expect(t == [
            CodeToken(kind: .inserted, text: "+a"),
            CodeToken(kind: .plain, text: "\n"),
            CodeToken(kind: .deleted, text: "-b"),
            CodeToken(kind: .plain, text: "\n c"),
        ])
        for alias in ["patch", "udiff", "DIFF", "language-diff"] {
            #expect(codeTokens("+a\n-b\n c", alias) == t, "\(alias)")
        }
    }

    @Test("a full diff tokenizes line by line")
    func fullDiffTokens() {
        let code = "--- a/f\n+++ b/f\n@@ -1 +1 @@\n-x\n+y\n z\n"
        let t = codeTokens(code, "diff")
        #expect(codeTexts(.meta, in: t) == ["--- a/f", "+++ b/f", "@@ -1 +1 @@"])
        #expect(codeTexts(.deleted, in: t) == ["-x"])
        #expect(codeTexts(.inserted, in: t) == ["+y"])
        #expect(codeJoined(t) == code)
        for token in t where token.kind != .plain { #expect(!token.text.contains("\n")) }
    }

    @Test("CRLF: the carriage return stays out of the line, in the plain gap")
    func crlf() {
        let code = "--- a\r\n+++ b\r\n@@ -1 +1 @@\r\n-x\r\n+y\r\n z\r\n"
        let lines = DiffParser.lines(code)
        #expect(lines.map(\.text) == ["--- a", "+++ b", "@@ -1 +1 @@", "-x", "+y", " z"])
        #expect(lines.map(\.kind) == [.meta, .meta, .meta, .deleted, .inserted, .plain])
        let t = codeTokens(code, "diff")
        #expect(codeTexts(.deleted, in: t) == ["-x"])
        #expect(codeTexts(.inserted, in: t) == ["+y"])
        #expect(t.filter { $0.kind != .plain }.allSatisfy { !$0.text.contains("\r") })
        #expect(codeJoined(t) == code)
    }

    @Test("--- / +++ are headers before the first hunk and for a --- directly followed by +++")
    func fileHeaders() {
        #expect(kinds("--- a\n+++ b\n@@ -1 +1 @@\n-x\n+y\n--- c\n+++ d\n@@ -1 +1 @@\n-p\n+q")
            == [.meta, .meta, .meta, .deleted, .inserted, .meta, .meta, .meta, .deleted, .inserted])
        // Without hunk lines yet, both are headers; `---` alone is one too.
        #expect(kinds("---\n+++") == [.meta, .meta])
    }

    @Test("-- and ++ lines inside a hunk are deleted and inserted lines")
    func dashesInsideHunk() {
        let code = "@@ -1,3 +1,3 @@\n-- sql comment\n--- also removed\n context\n++ added\n+++ added too\n-x"
        #expect(kinds(code) == [.meta, .deleted, .deleted, .plain, .inserted, .inserted, .deleted])
        let lines = DiffParser.lines(code)
        #expect(lines[1].text == "-- sql comment")
        #expect(lines[2].text == "--- also removed")
    }

    @Test("snippets without headers: plain +/- lines")
    func headerless() {
        #expect(kinds("-const a = 1\n+const a = 2\n") == [.deleted, .inserted])
        #expect(kinds("+\n-\n") == [.inserted, .deleted])
        #expect(kinds("a\n\nb") == [.plain, .plain, .plain])
    }

    @Test("extended git header lines are meta outside hunks and plain inside")
    func extendedHeaders() {
        let headers = [
            "index 1..2", "new file mode 100644", "deleted file mode 100644", "old mode 100644", "new mode 100755",
            "similarity index 90%", "rename from a", "rename to b", "copy from a", "copy to b",
            "Binary files a and b differ", "GIT binary patch",
        ]
        for header in headers {
            #expect(kinds("diff --git a b\n\(header)\n--- a\n+++ b\n") == [.meta, .meta, .meta, .meta], "\(header)")
        }
        // A context line that lost its leading space is not mistaken for a header inside a hunk.
        #expect(kinds("@@ -1 +1 @@\nindex = 5\n new file mode") == [.meta, .plain, .plain])
        // `diff --git` ends the previous file's hunk.
        #expect(kinds("@@ -1 +1 @@\n-a\ndiff --git a b\n--- a\n+++ b") == [.meta, .deleted, .meta, .meta, .meta])
    }

    @Test("empty input, a lone newline and trailing empty lines")
    func emptyInputs() {
        #expect(DiffParser.lines("").isEmpty)
        #expect(CodeTokenizer.tokenize("", language: "diff").isEmpty)
        #expect(DiffParser.lines("\n") == [DiffLine(kind: .plain, text: "")])
        #expect(DiffParser.lines("+a\n") == [DiffLine(kind: .inserted, text: "+a")])
        #expect(DiffParser.lines("+a\n\n").map(\.text) == ["+a", ""])
        #expect(DiffParser.lines("+a\n\n\n").map(\.text) == ["+a", "", ""])
        #expect(codeTokens("\n\n", "diff") == [CodeToken(kind: .plain, text: "\n\n")])
    }

    @Test("parser and tokenizer agree on every line, and Unicode survives")
    func parserMatchesTokenizer() {
        let code = "diff --git a/é b/é\n--- a/é\n+++ b/é\n@@ -1 +1 @@\n-日本語 🙂\n+テキスト 🙂\n ctx\n"
        let fromParser = DiffParser.lines(code).filter { $0.kind != .plain }.map { CodeToken(kind: $0.kind, text: $0.text) }
        let fromTokens = codeTokens(code, "diff").filter { $0.kind != .plain }
        #expect(fromParser == fromTokens)
        #expect(codeJoined(codeTokens(code, "diff")) == code)
        #expect(DiffParser.lines(code).map(\.text).joined(separator: "\n") + "\n" == code)
    }

    @Test("text without line breaks and weird bytes round-trips")
    func roundTrip() {
        for sample in ["+", "-", "@@", "\\", "+\r", "-\r\n", "\r", " \r\n \n", "+++", "---", "+a\r+b", "\u{0}+x", "🙂", "+🙂\n-🙂"] {
            #expect(codeJoined(codeTokens(sample, "diff")) == sample, "\(sample.debugDescription)")
        }
    }
}
