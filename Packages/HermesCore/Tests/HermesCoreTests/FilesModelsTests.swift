import Foundation
import Testing
@testable import HermesCore

@Suite("Files models")
struct FilesModelsTests {
    // MARK: Fixtures captured from a live dashboard (isolated home, managed root locked to a test tree)

    @Test("a locked root lists its entries with sizes, dates and mime types, and carries the policy")
    func lockedRootListing() throws {
        let listing = try Fixture.decode(FileListing.self, from: "files-list-locked")
        #expect(listing.path == "/private/tmp/hermes-ios/files-root")
        #expect(listing.parent == nil, "the locked root has no parent")
        #expect(listing.policy == FilesPolicy(lockedRoot: "/private/tmp/hermes-ios/files-root", canChangePath: false))
        let hello = try #require(listing.entries.first { $0.name == "hello.txt" })
        #expect(!hello.isDirectory)
        #expect(hello.size == 45)
        #expect(hello.mimeType == "text/plain")
        #expect(hello.modified != nil)
        #expect(hello.path == "/private/tmp/hermes-ios/files-root/hello.txt")
        let assets = try #require(listing.entries.first { $0.name == "assets" })
        #expect(assets.isDirectory)
        #expect(assets.size == nil)
        #expect(assets.kind == .folder)
    }

    @Test("the credential denylist never reaches the client: the server leaves those names out")
    func denylistedNamesAreAbsent() throws {
        let names = try Fixture.decode(FileListing.self, from: "files-list-locked").entries.map(\.name)
        for hidden in ["auth.json", "mcp-tokens", "pairing"] { #expect(!names.contains(hidden)) }
        #expect(!names.contains { $0.hasPrefix(".env") })
    }

    @Test("a broken symlink is listed as a file that opens nothing")
    func brokenLink() throws {
        let broken = try #require(Fixture.decode(FileListing.self, from: "files-list-locked").entries.first { $0.name == "broken-link" })
        #expect(broken.isBrokenLink)
        #expect(broken.size == nil)
        #expect(broken.kind == .brokenLink)
        #expect(broken.kind.preview == .downloadOnly)
    }

    @Test("a symbolic link lists under its own name with its target's path, and its row stays distinct")
    func symlinkIdentity() throws {
        let entries = try Fixture.decode(FileListing.self, from: "files-list-locked").entries
        let target = try #require(entries.first { $0.name == "hello.txt" })
        let link = try #require(entries.first { $0.name == "link-to-hello.txt" })
        #expect(link.path == target.path)
        #expect(link.id != target.id)
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    @Test("an unlocked install lists with a parent and no root, and may change path")
    func openListing() throws {
        let listing = try Fixture.decode(FileListing.self, from: "files-list-open")
        #expect(listing.parent == "/private/tmp/hermes-ios")
        #expect(listing.policy == .open)
        #expect(listing.policy.allows("/etc"))
    }

    @Test("a subfolder of the locked root has a parent inside the root")
    func subfolder() throws {
        let listing = try Fixture.decode(FileListing.self, from: "files-list-subfolder")
        #expect(listing.entries.map(\.name) == ["blue.png", "red.png"])
        #expect(listing.parent == "/private/tmp/hermes-ios/files-root")
        #expect(listing.entries.allSatisfy { $0.kind == .image })
    }

    @Test("the text preview carries the size on disk and says nothing is cut for a small file")
    func smallText() throws {
        let text = try Fixture.decode(FileText.self, from: "files-read-text")
        #expect(text.text == "Hello from the Files test tree.\nSecond line.\n")
        #expect(text.byteSize == 45)
        #expect(!text.isTruncated)
        #expect(!text.isBinary)
    }

    @Test("a file over the preview cap is truncated and still reports its real size")
    func truncatedText() throws {
        let text = try Fixture.decode(FileText.self, from: "files-read-text-truncated")
        #expect(text.isTruncated)
        #expect(text.byteSize == 1_488_890)
        #expect(text.byteSize > FileText.previewLimit)
    }

    @Test("the server's binary flag survives decoding")
    func binaryText() throws {
        let text = try Fixture.decode(FileText.self, from: "files-read-text-binary")
        #expect(text.isBinary)
        #expect(text.byteSize == 1000)
    }

    @Test("a write answers with the entry it made")
    func writeResult() throws {
        struct Reply: Decodable { var entry: FileEntry }
        let reply = try Fixture.decode(Reply.self, from: "files-write-result")
        #expect(reply.entry.name == "up.txt")
        #expect(reply.entry.size == 22)
        #expect(!reply.entry.isDirectory)
    }

    // MARK: Tolerance

    @Test("one malformed row does not hide the folder; a missing policy reads as unlocked")
    func tolerantListing() throws {
        let json = """
        {"path":"/p","entries":[
        {"name":"a","path":"/p/a","is_directory":false,"size":3,"mtime":1.5},
        {"path":7},
        {"path":"/p/b","is_directory":true}]}
        """
        let listing = try JSONDecoder().decode(FileListing.self, from: Data(json.utf8))
        #expect(listing.entries.map(\.name) == ["a", "b"], "the name falls back to the path's last component")
        #expect(listing.policy == .open)
        #expect(listing.parent == nil)
        #expect(listing.entries[0].modified == Date(timeIntervalSince1970: 1.5))
    }

    @Test("a lock without can_change_path cannot change the path")
    func lockImpliesNoChange() throws {
        let json = #"{"path":"/data","entries":[],"locked_root":"/data"}"#
        let listing = try JSONDecoder().decode(FileListing.self, from: Data(json.utf8))
        #expect(listing.policy == FilesPolicy(lockedRoot: "/data", canChangePath: false))
    }

    @Test("an entry survives a round trip through the cache encoding")
    func entryRoundTrip() throws {
        let entry = FileEntry(
            name: "a b.txt",
            path: "/x/a b.txt",
            isDirectory: false,
            size: 12,
            modified: Date(timeIntervalSince1970: 100),
            mimeType: "text/plain"
        )
        let decoded = try JSONDecoder().decode(FileEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
    }

    // MARK: Policy

    @Test("a locked policy allows its root and what is inside it, nothing else")
    func lockedPolicy() {
        let policy = FilesPolicy(lockedRoot: "/opt/data", canChangePath: false)
        #expect(policy.allows("/opt/data"))
        #expect(policy.allows("/opt/data/"))
        #expect(policy.allows("/opt/data/projects/x"))
        #expect(!policy.allows("/opt/database"), "a sibling that shares the prefix is outside")
        #expect(!policy.allows("/etc"))
        #expect(policy.topFolder == "/opt/data")
        #expect(FilesPolicy.open.topFolder == "/")
    }

    @Test("hidden means dot-names and the build folders the stock folder picker skips")
    func hiddenNames() {
        func hidden(_ name: String) -> Bool { FileEntry(name: name, path: "/x/\(name)", isDirectory: true).isHidden }
        for name in [".git", ".venv", "node_modules", "dist", "__pycache__", ".hidden-note"] { #expect(hidden(name), "\(name)") }
        for name in ["src", "README.md", "build.gradle", "distribution"] { #expect(!hidden(name), "\(name)") }
    }

    @Test("progress is a fraction only once the total is known")
    func progressFraction() {
        #expect(TransferProgress(completed: 50, total: 200).fraction == 0.25)
        #expect(TransferProgress(completed: 50, total: nil).fraction == nil)
        #expect(TransferProgress(completed: 5, total: 0).fraction == nil)
        #expect(TransferProgress(completed: 500, total: 200).fraction == 1)
    }
}

@Suite("File kinds and paths")
struct FileKindTests {
    @Test("extensions pick the kind, case-insensitively, and the kind picks the preview")
    func kinds() {
        func kind(_ name: String, _ mime: String? = nil) -> FileKind { FileKind(name: name, mimeType: mime) }
        #expect(kind("README.md") == .markdown)
        #expect(kind("notes.TXT") == .text)
        #expect(kind("main.swift") == .code)
        #expect(kind("data.json") == .code)
        #expect(kind("photo.HEIC") == .image)
        #expect(kind("paper.pdf") == .pdf)
        #expect(kind("sheet.xlsx") == .document)
        #expect(kind("song.mp3") == .audio)
        #expect(kind("clip.mov") == .video)
        #expect(kind("bundle.tar.gz") == .archive)
        #expect(kind("blob.bin") == .binary)
        #expect(kind("Dockerfile") == .code)
        #expect(kind(".gitignore") == .text)
        #expect(FileKind.markdown.preview == .text)
        #expect(FileKind(name: "Ada.VCF") == .contact)
        #expect(FileKind(name: "ada", mimeType: "text/x-vcard; charset=utf-8") == .contact)
        #expect(FileKind.pdf.preview == .quickLook)
        #expect(FileKind.archive.preview == .downloadOnly)
        #expect(FileKind.folder.preview == FileKind.Preview.none)
    }

    @Test("an unknown extension falls back to the mime type, and octet-stream stays unknown for the server to judge")
    func mimeFallback() {
        #expect(FileKind(name: "x.weird", mimeType: "image/x-weird") == .image)
        #expect(FileKind(name: "x.weird", mimeType: "text/x-script") == .text)
        #expect(FileKind(name: "x.weird", mimeType: "application/octet-stream") == .unknown)
        #expect(FileKind(name: "noextension") == .unknown)
        #expect(FileKind.unknown.preview == .text)
    }

    @Test("a dot-file has no extension")
    func dotFiles() {
        #expect(FilePaths.extension(of: ".zshrc").isEmpty)
        #expect(FilePaths.extension(of: "a.tar.GZ") == "gz")
        #expect(FilePaths.extension(of: "trailing.").isEmpty)
    }

    @Test("path arithmetic")
    func paths() {
        #expect(FilePaths.name(of: "/a/b/c.txt") == "c.txt")
        #expect(FilePaths.name(of: "/a/b/") == "b")
        #expect(FilePaths.name(of: "/") == "/")
        #expect(FilePaths.parent(of: "/a/b") == "/a")
        #expect(FilePaths.parent(of: "/a") == "/")
        #expect(FilePaths.parent(of: "/") == nil)
        #expect(FilePaths.join("/a", "b") == "/a/b")
        #expect(FilePaths.join("/", "b") == "/b")
        #expect(FilePaths.join("/a/", "b") == "/a/b")
        #expect(FilePaths.isAncestor("/a", of: "/a/b"))
        #expect(!FilePaths.isAncestor("/a", of: "/ab"))
        #expect(!FilePaths.isAncestor("/a", of: "/a"))
        #expect(FilePaths.isAncestor("/", of: "/a"))
        #expect(FilePaths.relative("/a/b/c", to: "/a") == "b/c")
        #expect(FilePaths.relative("/a", to: "/a") == ".")
        #expect(FilePaths.relative("/x", to: "/a") == nil)
        #expect(FilePaths.relative("/x", to: "/") == "x")
    }

    @Test("crumbs run from the top folder down; a path outside the top starts at the filesystem root")
    func crumbs() {
        let inside = FilePaths.crumbs(for: "/opt/data/projects/app", from: "/opt/data")
        #expect(inside.map(\.name) == ["data", "projects", "app"])
        #expect(inside.map(\.path) == ["/opt/data", "/opt/data/projects", "/opt/data/projects/app"])
        #expect(FilePaths.crumbs(for: "/opt/data", from: "/opt/data", topName: "Files").map(\.name) == ["Files"])
        let free = FilePaths.crumbs(for: "/Users/me/src", from: "/")
        #expect(free.map(\.name) == ["/", "Users", "me", "src"])
        #expect(free.map(\.path) == ["/", "/Users", "/Users/me", "/Users/me/src"])
        let outside = FilePaths.crumbs(for: "/etc/ssh", from: "/opt/data")
        #expect(outside.map(\.name) == ["/", "etc", "ssh"])
    }

    @Test("a collision gets the next free number before the extension, case-insensitively")
    func uniqueNames() {
        #expect(FilePaths.uniqueName("a.txt", avoiding: []) == "a.txt")
        #expect(FilePaths.uniqueName("a.txt", avoiding: ["a.txt"]) == "a 2.txt")
        #expect(FilePaths.uniqueName("a.txt", avoiding: ["A.TXT", "a 2.txt"]) == "a 3.txt")
        #expect(FilePaths.uniqueName("notes", avoiding: ["notes"]) == "notes 2")
        #expect(FilePaths.uniqueName(".profile", avoiding: [".profile"]) == ".profile 2")
        #expect(FilePaths.uniqueName("a.tar.gz", avoiding: ["a.tar.gz"]) == "a.tar 2.gz")
    }
}
