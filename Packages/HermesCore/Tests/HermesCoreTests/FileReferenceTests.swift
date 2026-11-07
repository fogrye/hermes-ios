import Testing
@testable import HermesCore

@Suite("File references")
struct FileReferenceTests {
    @Test("a file inside the chat's folder is written relative to it, a folder gets @folder")
    func relative() {
        #expect(
            FileReference.mention(path: "/work/app/src/main.swift", isDirectory: false, relativeTo: "/work/app")
                == "@file:src/main.swift"
        )
        #expect(FileReference.mention(path: "/work/app/src", isDirectory: true, relativeTo: "/work/app") == "@folder:src")
    }

    @Test("outside the folder, or without one, the path stays absolute")
    func absolute() {
        #expect(FileReference.mention(path: "/etc/hosts", isDirectory: false, relativeTo: "/work/app") == "@file:/etc/hosts")
        #expect(FileReference.mention(path: "/work/app/a.txt", isDirectory: false) == "@file:/work/app/a.txt")
        #expect(
            FileReference.mention(path: "/work/appendix/a.txt", isDirectory: false, relativeTo: "/work/app")
                == "@file:/work/appendix/a.txt"
        )
    }

    @Test("the folder itself is mentioned by its absolute path, not as a dot")
    func theFolderItself() {
        #expect(FileReference.mention(path: "/work/app", isDirectory: true, relativeTo: "/work/app") == "@folder:/work/app")
    }

    @Test("a value the pattern would split is quoted in the first quote it does not contain")
    func quoting() {
        #expect(FileReference.quoted("plain/path.txt") == "plain/path.txt")
        #expect(FileReference.quoted("my notes.md") == "`my notes.md`")
        #expect(FileReference.quoted("a (1).txt") == "`a (1).txt`")
        #expect(FileReference.quoted("it`s here.txt") == "\"it`s here.txt\"")
        #expect(FileReference.quoted("a `b` c") == "\"a `b` c\"")
        #expect(
            FileReference.quoted("x'`\" y") == "x'`\" y",
            "with every quote kind present the value stays bare, like the server's formatter"
        )
        #expect(FileReference.mention(path: "/w/Ünï ✓/файл.txt", isDirectory: false, relativeTo: "/w") == "@file:`Ünï ✓/файл.txt`")
        #expect(FileReference.mention(path: "/w/a b/c.txt", isDirectory: false, relativeTo: "/w") == "@file:`a b/c.txt`")
    }
}
