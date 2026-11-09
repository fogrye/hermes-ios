import Foundation
import HermesCore
import Synchronization
import Testing

@testable import HermesNetworking

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func makeClient(
    _ credential: Credential? = nil, transport: FakeHTTPTransport, expired: Counter = Counter()
) -> DashboardClient {
    let credential = credential ?? .bearer(TokenSet(
        accessToken: "T", refreshToken: "RT", expiresAt: epoch.addingTimeInterval(3600), provider: "basic", userID: "tester"
    ))
    return DashboardClient(
        account: Account(server: testServer, credential: credential, displayName: "Tester"), store: nil, transport: transport,
        now: { epoch }, onSessionExpired: { expired.increment() }
    )
}

// Captured from a live 0.22.7 dashboard (managed root locked to a test tree).
private let listingJSON = #"""
{"path":"/private/tmp/files-root/assets","parent":"/private/tmp/files-root","entries":[
 {"name":"blue.png","path":"/private/tmp/files-root/assets/blue.png","is_directory":false,"size":293,
  "mtime":1794077707.795603,"mime_type":"image/png"}],
 "root":"/private/tmp/files-root","locked_root":"/private/tmp/files-root","can_change_path":false}
"""#

private let writtenJSON = #"""
{"ok":true,"entry":{"name":"up.txt","path":"/private/tmp/files-root/up.txt","is_directory":false,"size":22,
 "mtime":1794077829.49,"mime_type":"text/plain"},
 "path":"/private/tmp/files-root/up.txt","root":"/private/tmp/files-root","locked_root":"/private/tmp/files-root","can_change_path":false}
"""#

private func scratchFile(_ name: String = "payload.bin", bytes: Int) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("files-client-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0) }).write(to: url)
    return url
}

private func scratchDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("files-client-dest-\(UUID().uuidString)")
}

@Suite("DashboardClient – files")
struct FilesClientTests {
    // MARK: Listing and reading

    @Test("a listing asks for the path and decodes the policy; no path means the server's default folder")
    func listing() async throws {
        let transport = FakeHTTPTransport { _ in .json(listingJSON) }
        let client = makeClient(transport: transport)
        let listing = try await client.listFiles(path: "/private/tmp/files-root/assets")
        _ = try await client.listFiles(path: nil)
        #expect(transport.requests[0].method == "GET")
        #expect(transport.requests[0].path == "/api/files")
        #expect(transport.requests[0].query == ["path": "/private/tmp/files-root/assets"])
        #expect(transport.requests[1].query.isEmpty)
        #expect(listing.policy.lockedRoot == "/private/tmp/files-root")
        #expect(listing.entries.map(\.name) == ["blue.png"])
    }

    @Test("paths with spaces, plus signs, ampersands and non-ASCII letters arrive intact")
    func awkwardPaths() async throws {
        let transport = FakeHTTPTransport { _ in .json(listingJSON) }
        let path = "/srv/My Files/a+b & c/Ünï ✓"
        _ = try await makeClient(transport: transport).listFiles(path: path)
        #expect(transport.requests[0].query["path"] == path)
        let raw = try #require(transport.requests[0].request.url?.absoluteString)
        #expect(!raw.contains("+"), "a plus would be read as a space by the server")
        #expect(!raw.contains(" "))
    }

    @Test("the profile's working folder comes from default-cwd")
    func defaultDirectory() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"cwd":"/Users/me/work","branch":"main"}"#) }
        let cwd = try await makeClient(transport: transport).defaultDirectory(profile: "scout")
        #expect(cwd == "/Users/me/work")
        #expect(transport.requests[0].path == "/api/fs/default-cwd")
        #expect(transport.requests[0].query == ["profile": "scout"])
    }

    @Test("text is read through read-text for the named profile")
    func readText() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"binary":false,"byteSize":45,"language":"text","mimeType":"text/plain","#
                    + #""path":"/p/hello.txt","text":"Hello","truncated":false}"#
            )
        }
        let text = try await makeClient(transport: transport).readText(path: "/p/hello.txt", profile: nil)
        #expect(transport.requests[0].path == "/api/fs/read-text")
        #expect(transport.requests[0].query == ["path": "/p/hello.txt"])
        #expect(text.text == "Hello")
        #expect(text.byteSize == 45)
    }

    // MARK: Errors

    @Test("the server's refusals become the errors the screens word")
    func errors() async {
        let cases: [(Int, String, FilesError)] = [
            (404, "Path not found", .notFound),
            (400, "Path is not a directory", .notADirectory),
            (400, "Path points to a directory", .notAFile),
            (400, "Path cannot contain '..'", .invalidPath("Path cannot contain '..'")),
            (403, "Path outside managed files root", .outsideRoot),
            (403, "Directory is not readable", .denied("Directory is not readable")),
            (403, "Access to sensitive files is not allowed", .denied("Access to sensitive files is not allowed")),
            (413, "File is too large", .tooLarge),
            (409, "File already exists", .exists),
            (409, "A directory already exists at that path", .exists),
            (409, "database is locked", .busy("database is locked")),
        ]
        for (status, detail, expected) in cases {
            let transport = FakeHTTPTransport { _ in .json(status, #"{"detail":"\#(detail)"}"#) }
            await #expect(throws: expected, "\(status) \(detail)") {
                _ = try await makeClient(transport: transport).listFiles(path: "/x")
            }
        }
    }

    @Test("a bare Not Found on the listing means the server has no file browser; on anything else it is just missing")
    func routeMissing() async {
        let transport = FakeHTTPTransport { _ in .json(404, #"{"detail":"Not Found"}"#) }
        await #expect(throws: FilesError.unavailable) { _ = try await makeClient(transport: transport).listFiles(path: nil) }
        await #expect(throws: FilesError.notFound) {
            _ = try await makeClient(transport: transport).readText(path: "/x", profile: nil)
        }
    }

    @Test("other failures stay dashboard errors")
    func otherFailures() async {
        let transport = FakeHTTPTransport { _ in .json(500, #"{"detail":"Could not read directory: boom"}"#) }
        await #expect(throws: DashboardError.http(status: 500, detail: "Could not read directory: boom")) {
            _ = try await makeClient(transport: transport).listFiles(path: "/x")
        }
    }

    // MARK: Download

    @Test("a download goes to the folder under the file's own name, authenticated by header, with the path in the query")
    func download() async throws {
        let transport = FakeHTTPTransport { _ in
            FakeHTTPTransport.Reply(status: 200, headers: ["Content-Type": "application/pdf"], body: Data("%PDF-1.4".utf8))
        }
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let progress = Mutex<[TransferProgress]>([])
        let entry = FileEntry(name: "paper.pdf", path: "/p/paper.pdf", isDirectory: false, size: 8)
        let client = makeClient(transport: transport)
        let url = try await client.download(entry, into: directory) { value in progress.withLock { $0.append(value) } }
        #expect(url == directory.appendingPathComponent("paper.pdf"))
        #expect(try Data(contentsOf: url) == Data("%PDF-1.4".utf8))
        let request = try #require(transport.requests.first)
        #expect(request.path == "/api/files/download")
        #expect(request.query == ["path": "/p/paper.pdf"])
        #expect(request.header("Authorization") == "Bearer T")
        #expect(!(request.request.url?.absoluteString.contains("token") ?? true), "the session token never goes in a URL")
        #expect(progress.withLock { $0.last?.completed } == 8)
    }

    @Test("media goes through the stream route, which has no size cap")
    func mediaStreams() async throws {
        let transport = FakeHTTPTransport { _ in .empty(200) }
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let huge = FileEntry(name: "talk.MP4", path: "/p/talk.MP4", isDirectory: false, size: 900 * 1024 * 1024)
        _ = try await makeClient(transport: transport).download(huge, into: directory) { _ in }
        #expect(transport.requests[0].path == "/api/files/stream")
    }

    @Test("a file over the download cap is refused before any request")
    func overTheCap() async {
        let transport = FakeHTTPTransport { _ in .empty(200) }
        let entry = FileEntry(name: "dump.sql", path: "/p/dump.sql", isDirectory: false, size: 101 * 1024 * 1024)
        await #expect(throws: FilesError.tooLarge) {
            _ = try await makeClient(transport: transport).download(entry, into: scratchDirectory()) { _ in }
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("a refused download leaves nothing behind and says why")
    func refusedDownload() async {
        let transport = FakeHTTPTransport { _ in .json(403, #"{"detail":"Access to sensitive files is not allowed"}"#) }
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = FileEntry(name: "a.txt", path: "/p/a.txt", isDirectory: false, size: 1)
        await #expect(throws: FilesError.denied("Access to sensitive files is not allowed")) {
            _ = try await makeClient(transport: transport).download(entry, into: directory) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("a.txt").path))
    }

    @Test("a name that is not one path component cannot escape the folder")
    func safeNames() {
        #expect(DashboardClient.safeFileName("../../etc/passwd") == ".._.._etc_passwd")
        #expect(DashboardClient.safeFileName("a/b.txt") == "a_b.txt")
        #expect(DashboardClient.safeFileName("..") == "file")
        #expect(DashboardClient.safeFileName("  ") == "file")
        #expect(DashboardClient.safeFileName("Ünï ✓.txt") == "Ünï ✓.txt")
    }

    @Test("a 401 on a download refreshes the token once and retries with the new one")
    func downloadRefreshesAfter401() async throws {
        let refreshes = Counter()
        let transport = FakeHTTPTransport { request in
            if request.path == "/auth/native/refresh" {
                refreshes.increment()
                return .json(#"{"access_token":"NEW","refresh_token":"RT2","expires_in":3600,"token_type":"Bearer","provider":"basic"}"#)
            }
            let authorized = request.header("Authorization") == "Bearer NEW"
            return authorized ? FakeHTTPTransport.Reply(status: 200, body: Data("ok".utf8)) : .json(401, "{}")
        }
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = FileEntry(name: "a.txt", path: "/p/a.txt", isDirectory: false, size: 2)
        let url = try await makeClient(transport: transport).download(entry, into: directory) { _ in }
        #expect(try Data(contentsOf: url) == Data("ok".utf8))
        #expect(refreshes.value == 1)
        #expect(transport.requests(path: "/api/files/download").count == 2)
    }

    @Test("a sign-in proxy redirect during a download lapses the proxy session, it never signs the account out")
    func proxyRedirectLapsesTheProxyOnly() async {
        let expired = Counter()
        let transport = FakeHTTPTransport { _ in .empty(302, headers: ["Location": "https://login.example.com/?rd=x"]) }
        let entry = FileEntry(name: "a.txt", path: "/p/a.txt", isDirectory: false, size: 2)
        await #expect(throws: AuthError.proxySessionExpired) {
            _ = try await makeClient(transport: transport, expired: expired).download(entry, into: scratchDirectory()) { _ in }
        }
        #expect(expired.value == 0)
    }

    // MARK: Upload

    @Test("a small file goes as one JSON request with a data URL and the overwrite flag")
    func smallUpload() async throws {
        let transport = FakeHTTPTransport { _ in .json(writtenJSON) }
        let source = try scratchFile(bytes: 200)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let entry = try await makeClient(transport: transport)
            .upload(fileAt: source, to: "/private/tmp/files-root/up.txt", overwrite: false) { _ in }
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/files/upload")
        #expect(request.json == .object([
            "path": .string("/private/tmp/files-root/up.txt"),
            "data_url": .string("data:application/octet-stream;base64,\(try Data(contentsOf: source).base64EncodedString())"),
            "overwrite": .bool(false),
        ]))
        #expect(entry.name == "up.txt")
        #expect(entry.size == 22)
    }

    @Test("a file over a megabyte goes as a multipart stream: path and overwrite first, then the file, byte for byte")
    func largeUpload() async throws {
        let transport = FakeHTTPTransport { _ in .json(writtenJSON) }
        let size = 1024 * 1024 + 37
        let source = try scratchFile("big.bin", bytes: size)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let progress = Mutex<[TransferProgress]>([])
        _ = try await makeClient(transport: transport).upload(fileAt: source, to: "/srv/in/big.bin", overwrite: true) { value in
            progress.withLock { $0.append(value) }
        }
        let request = try #require(transport.requests.first)
        #expect(request.path == "/api/files/upload-stream")
        let contentType = try #require(request.header("Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        let body = try #require(request.request.httpBody)
        let text = String(data: body.prefix(400), encoding: .utf8) ?? ""
        #expect(text.hasPrefix("--\(boundary)\r\nContent-Disposition: form-data; name=\"path\"\r\n\r\n/srv/in/big.bin\r\n"))
        #expect(text.contains("name=\"overwrite\"\r\n\r\ntrue\r\n"))
        #expect(text.contains("name=\"file\"; filename=\"big.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n"))
        #expect(body.suffix(boundary.utf8.count + 8) == Data("\r\n--\(boundary)--\r\n".utf8))
        let original = try Data(contentsOf: source)
        let start = try #require(body.range(of: Data("octet-stream\r\n\r\n".utf8))).upperBound
        #expect(body[start..<(start + size)] == original)
        #expect(progress.withLock { $0.last?.completed } == Int64(body.count))
    }

    @Test("an upload that meets a file of that name is reported as existing, not as a failure")
    func uploadCollision() async throws {
        let transport = FakeHTTPTransport { _ in .json(409, #"{"detail":"File already exists"}"#) }
        let source = try scratchFile(bytes: 10)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        await #expect(throws: FilesError.exists) {
            _ = try await makeClient(transport: transport).upload(fileAt: source, to: "/p/a.txt", overwrite: false) { _ in }
        }
    }

    @Test("the staged multipart body is removed after the upload, whatever the outcome")
    func stagingIsCleanedUp() async throws {
        let transport = FakeHTTPTransport { _ in .json(500, #"{"detail":"boom"}"#) }
        let source = try scratchFile("big.bin", bytes: 1024 * 1024 + 1)
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let before = stagedUploads()
        _ = try? await makeClient(transport: transport).upload(fileAt: source, to: "/p/big.bin", overwrite: false) { _ in }
        #expect(stagedUploads() == before)
    }

    private func stagedUploads() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("hermes-upload-") })
    }

    @Test("a file over the server's cap is refused before it is read")
    func uploadOverTheCap() async throws {
        let transport = FakeHTTPTransport { _ in .empty(200) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("files-cap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("sparse.bin")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: UInt64(DashboardClient.transferLimit) + 1)
        try handle.close()
        await #expect(throws: FilesError.tooLarge) {
            _ = try await makeClient(transport: transport).upload(fileAt: source, to: "/p/sparse.bin", overwrite: false) { _ in }
        }
        #expect(transport.requests.isEmpty)
    }

    // MARK: Folders

    @Test("a new folder posts its absolute path and returns the entry")
    func makeFolder() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"ok":true,"entry":{"name":"made","path":"/p/made","is_directory":true,"size":null,"#
                    + #""mtime":1.0,"mime_type":null},"path":"/p/made"}"#
            )
        }
        let entry = try await makeClient(transport: transport).makeFolder(at: "/p/made")
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/files/mkdir")
        #expect(request.json == .object(["path": .string("/p/made")]))
        #expect(entry.isDirectory)
        #expect(entry.name == "made")
    }

    @Test("a file in the way of a new folder is a collision")
    func folderOverFile() async {
        let transport = FakeHTTPTransport { _ in .json(409, #"{"detail":"A file already exists at that path"}"#) }
        await #expect(throws: FilesError.exists) { _ = try await makeClient(transport: transport).makeFolder(at: "/p/a.txt") }
    }
}
