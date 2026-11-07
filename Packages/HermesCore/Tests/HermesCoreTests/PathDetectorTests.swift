import Testing
@testable import HermesCore

@Suite("Path detection")
struct PathDetectorTests {
    @Test("a code span that is one path is reported with its position", arguments: [
        ("README.md", "README.md", nil as Int?),
        ("src/main.py", "src/main.py", nil),
        ("src/main.py:42", "src/main.py", 42),
        ("src/main.py:42:7", "src/main.py", 42),
        ("src/main.py#L42", "src/main.py", 42),
        ("./scripts/run.sh", "./scripts/run.sh", nil),
        ("../shared/types.ts", "../shared/types.ts", nil),
        ("/Users/me/app/Package.swift", "/Users/me/app/Package.swift", nil),
        ("docs/", "docs/", nil),
        ("  app/Map.swift  ", "app/Map.swift", nil),
        ("a/b/.gitignore", "a/b/.gitignore", nil),
        ("Makefile", nil, nil),
    ])
    func codeSpans(_ code: String, _ path: String?, _ line: Int?) {
        let found = PathDetector.path(inCode: code)
        #expect(found?.text == path)
        #expect(found?.line == line)
    }

    @Test("code that is not a file is left alone", arguments: [
        "console.log", "Math.sum", "a/b", "and/or", "GET /api/files", "/api/files", "foo.bar()", "v1.2.3", "3.14", "1.0",
        "e.g.", "--flag", "-rf", "https://example.com/a.md", "$HOME/a.md", "x = a.md", "", "   ", "/", "./", "~", ".env",
        "src/utils", "ssh://host/a.py", "a//b.py", "#readme.md", "file.unknownext", "obj.method", "self.id",
    ])
    func notFiles(_ code: String) {
        #expect(PathDetector.path(inCode: code) == nil)
    }

    @Test("a folder inside the chat's folder needs no extension, one outside it does")
    func insideTheChatFolder() {
        #expect(PathDetector.path(inCode: "/work/beacon/src", cwd: "/work/beacon")?.text == "/work/beacon/src")
        #expect(PathDetector.path(inCode: "/work/beacon", cwd: "/work/beacon")?.text == "/work/beacon")
        #expect(PathDetector.path(inCode: "/work/other/src", cwd: "/work/beacon") == nil)
        #expect(PathDetector.path(inCode: "/work/beacon-two/src", cwd: "/work/beacon") == nil)
        #expect(PathDetector.path(inCode: "/work/beacon/../x/src", cwd: "/work/beacon") == nil)
        #expect(PathDetector.path(inCode: "/work/beacon/src") == nil)
    }

    @Test("files are found in prose with their ranges, without sentence punctuation")
    func prose() {
        let text = "I edited src/main.py, then README.md. See (docs/design.md:12) and `tests/`; not https://x.io/a.md or console.log."
        let found = PathDetector.paths(in: text)
        #expect(found.map(\.text) == ["src/main.py", "README.md", "docs/design.md", "tests/"])
        #expect(found.map(\.line) == [nil, nil, 12, nil])
        #expect(text[found[0].range] == "src/main.py")
        #expect(text[found[2].range] == "docs/design.md:12")
        #expect(found[3].isFolder)
    }

    @Test("a command's path arguments are found")
    func commands() {
        let found = PathDetector.paths(in: "git diff --stat -- src/net.py && cat --file=docs/design.md /tmp/out.log")
        #expect(found.map(\.text) == ["src/net.py", "docs/design.md", "/tmp/out.log"])
    }

    @Test("paths resolve against the chat's folder, with dots collapsed")
    func resolving() {
        #expect(PathDetector.resolve("src/main.py", cwd: "/work/beacon") == "/work/beacon/src/main.py")
        #expect(PathDetector.resolve("./src/../README.md", cwd: "/work/beacon/") == "/work/beacon/README.md")
        #expect(PathDetector.resolve("../x.md", cwd: "/work/beacon") == "/work/x.md")
        #expect(PathDetector.resolve("/etc/hosts", cwd: "/work/beacon") == "/etc/hosts")
        #expect(PathDetector.resolve("/etc/hosts", cwd: nil) == "/etc/hosts")
        #expect(PathDetector.resolve("src/main.py", cwd: nil) == nil)
        #expect(PathDetector.resolve("~/a.md", cwd: "/work") == nil)
        #expect(PathDetector.resolve("../../../../x.md", cwd: "/work") == nil)
    }
}
