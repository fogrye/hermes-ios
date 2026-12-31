import Foundation
import HermesCore

/// The managed-files routes (`FilesServicing`). Downloads and uploads authenticate with the account's own credential in the
/// request headers, like every other call, so they work on every surface; the ticketed URLs (`POST /api/files/ticket`) are
/// for browser tabs and the stock dashboard does not serve them (`browser_files` is off there, the route answers 404).
extension DashboardClient: FilesServicing {
    /// The server's cap on a download through `/api/files/download` and on an upload (`_MANAGED_FILE_MAX_BYTES`).
    static let transferLimit: Int64 = 100 * 1024 * 1024
    /// Up to this size an upload is one JSON request with a data URL; above it a multipart stream (no base64 inflation).
    static let smallUploadLimit: Int64 = 1024 * 1024
    /// Extensions `/api/files/stream` serves (`_STREAMABLE_MEDIA_EXTENSIONS`): it has no size cap, `download` has.
    private static let streamable: Set<String> = ["avi", "flac", "m4a", "mkv", "mov", "mp3", "mp4", "ogg", "opus", "wav", "webm"]

    public func listFiles(path: String?) async throws -> FileListing {
        let (data, response) = try await send(Call(
            method: .get, path: "/api/files", query: [URLQueryItem(name: "path", value: path)], scope: .side
        ))
        try Self.ensureFilesSuccess(data, response, listing: true)
        return try decodeJSON(FileListing.self, from: data)
    }

    public func defaultDirectory(profile: String?) async throws -> String {
        struct Reply: Decodable { var cwd: String }
        let (data, response) = try await send(Call(method: .get, path: "/api/fs/default-cwd", query: [profileItem(profile)], scope: .side))
        try Self.ensureFilesSuccess(data, response)
        return try decodeJSON(Reply.self, from: data).cwd
    }

    public func readText(path: String, profile: String?) async throws -> FileText {
        let query = [URLQueryItem(name: "path", value: path), profileItem(profile)]
        let (data, response) = try await send(Call(method: .get, path: "/api/fs/read-text", query: query, scope: .side))
        try Self.ensureFilesSuccess(data, response)
        return try decodeJSON(FileText.self, from: data)
    }

    public func download(
        _ entry: FileEntry, into directory: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> URL {
        let streams = Self.streamable.contains(FilePaths.extension(of: entry.name))
        if !streams, let size = entry.size, size > Self.transferLimit { throw FilesError.tooLarge }
        let route = streams ? "/api/files/stream" : "/api/files/download"
        let destination = directory.appendingPathComponent(Self.safeFileName(entry.name))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let (data, response) = try await authenticated(
            { transferRequest(.get, route, query: [URLQueryItem(name: "path", value: entry.path)]) },
            scope: .side,
            deliver: { request in
                try await deliverTransfer(request) { try await transport.download(request, to: destination, progress: progress) }
            }
        )
        try Self.ensureFilesSuccess(data, response)
        return destination
    }

    public func upload(
        fileAt fileURL: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> FileEntry {
        let size = (try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        if size > Self.transferLimit { throw FilesError.tooLarge }
        let data: Data
        let response: HTTPURLResponse
        if size <= Self.smallUploadLimit {
            let body = try await Self.smallUploadBody(fileURL, to: path, overwrite: overwrite)
            (data, response) = try await send(Call(
                method: .post, path: "/api/files/upload", body: body, timeout: Self.uploadTimeout, scope: .side
            ))
            progress(TransferProgress(completed: size, total: size))
        } else {
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-upload-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            let multipart = try await Self.multipartBody(for: fileURL, to: path, overwrite: overwrite, staging: staging)
            (data, response) = try await authenticated(
                {
                    var request = transferRequest(.post, "/api/files/upload-stream", query: [])
                    request.setValue(multipart.contentType, forHTTPHeaderField: "Content-Type")
                    return request
                },
                scope: .side,
                deliver: { request in
                    try await deliverTransfer(request) {
                        try await transport.upload(request, bodyFile: multipart.fileURL, progress: progress)
                    }
                }
            )
        }
        try Self.ensureFilesSuccess(data, response)
        return try Self.writtenEntry(in: data)
    }

    /// The one-request JSON body of a small upload. Reading and base64-encoding the file run off this actor, so other
    /// requests are not held up behind them.
    @concurrent
    private static func smallUploadBody(_ fileURL: URL, to path: String, overwrite: Bool) async throws -> Data {
        let encoded = try Data(contentsOf: fileURL).base64EncodedString()
        return try json([
            "path": .string(path), "data_url": .string("data:application/octet-stream;base64,\(encoded)"), "overwrite": .bool(overwrite),
        ])
    }

    /// Copies the file into the multipart body file `staging` (up to 100 MiB), off this actor.
    @concurrent
    private static func multipartBody(for fileURL: URL, to path: String, overwrite: Bool, staging: URL) async throws -> MultipartBody {
        try MultipartBody.write(
            fields: [("path", path), ("overwrite", overwrite ? "true" : "false")], fileField: "file",
            fileName: FilePaths.name(of: path), mimeType: "application/octet-stream", source: fileURL, to: staging
        )
    }

    public func uploadImage(
        _ data: Data,
        mimeType: String,
        filename: String,
        profile: String?,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> HostImage? {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-image-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        try await Self.writeImageBody(data, mimeType: mimeType, filename: filename, to: staging)
        let (answer, response) = try await authenticated(
            {
                var request = transferRequest(.post, "/api/chat/image-upload", query: [profileItem(profile)])
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                // URLSession's idle timer: once the whole body is in the send buffer it sees nothing move until the answer,
                // and on a weak uplink the buffer drains for minutes. 60 s gave up on a 900 kB picture at 8 kB/s.
                request.timeoutInterval = Self.uploadTimeout
                return request
            },
            scope: .side,
            deliver: { request in
                try await deliverTransfer(request) { try await transport.upload(request, bodyFile: staging, progress: progress) }
            }
        )
        if response.statusCode == 405 || (response.statusCode == 404 && errorDetail(in: answer) == "Not Found") { return nil }
        try Self.ensureSuccess(answer, response)
        struct Reply: Decodable {
            var path: String
            var mime: String
            enum CodingKeys: String, CodingKey { case path, mime = "mime_type" }
        }
        let reply = try decodeJSON(Reply.self, from: answer)
        return HostImage(path: reply.path, mime: reply.mime)
    }

    @concurrent
    private static func writeImageBody(_ data: Data, mimeType: String, filename: String, to staging: URL) async throws {
        try json([
            "data_url": .string("data:\(mimeType);base64,\(data.base64EncodedString())"), "filename": .string(filename),
        ]).write(to: staging)
    }

    public func makeFolder(at path: String) async throws -> FileEntry {
        let (data, response) = try await send(Call(
            method: .post, path: "/api/files/mkdir", body: try Self.json(["path": .string(path)]), scope: .side
        ))
        try Self.ensureFilesSuccess(data, response)
        return try Self.writtenEntry(in: data)
    }

    // MARK: Plumbing

    /// A big upload holds the connection for as long as the bytes take; the transport's own task timeout (no data moving)
    /// still applies.
    private static let uploadTimeout: TimeInterval = 10 * 60

    /// A transfer request with the account's credential and proxy cookies already on it: the transport sends exactly this
    /// request, so whatever is not set here never goes out (the cookies once went onto a copy that was never sent, and every
    /// download and upload reached a sign-in proxy as an anonymous request).
    private func transferRequest(_ method: HTTPMethod, _ path: String, query: [URLQueryItem]) -> URLRequest {
        var request = URLRequest.make(
            method,
            account.server.url(path, query: query),
            headers: account.credential.authorizationHeaders,
            timeout: Self.uploadTimeout
        )
        request.attachProxyCookies(account.proxyCookies, now: now())
        return request
    }

    /// One transfer attempt. A sign-in proxy answering instead of the gateway is settled by `authenticated` like for every
    /// other call: this request fails, the account stays.
    private func deliverTransfer(
        _ request: URLRequest, _ transfer: () async throws -> (Data, HTTPURLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await mappingTransportErrors(transfer)
        return try gatewayAnswered(request, data, response, htmlSuccessIsChallenge: false)
    }

    /// The `entry` of a write's answer (`{ok, entry, path, …}`).
    private static func writtenEntry(in data: Data) throws -> FileEntry {
        struct Reply: Decodable { var entry: FileEntry }
        return try decodeJSON(Reply.self, from: data).entry
    }

    /// A name that is one path component: no separators, no control characters.
    static func safeFileName(_ name: String) -> String {
        let cleaned = name.unicodeScalars.map { $0 == "/" || $0.properties.generalCategory == .control ? "_" : Character($0) }
        let text = String(cleaned).trimmingCharacters(in: .whitespaces)
        return text.isEmpty || text == "." || text == ".." ? "file" : text
    }

    /// Words the server's refusals as `FilesError`. `listing` marks the listing route, where a bare 404 means "no such route".
    static func ensureFilesSuccess(_ data: Data, _ response: HTTPURLResponse, listing: Bool = false) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        let detail = errorDetail(in: data)
        let lowered = detail?.lowercased() ?? ""
        switch response.statusCode {
        case 404:
            // FastAPI answers a missing route with exactly "Not Found"; the files routes say what they could not find.
            if detail == "Not Found" || detail == nil { throw listing ? FilesError.unavailable : FilesError.notFound }
            throw FilesError.notFound
        case 400:
            if lowered.contains("not a directory") { throw FilesError.notADirectory }
            if lowered.contains("not a file") || lowered.contains("points to a directory") { throw FilesError.notAFile }
            throw FilesError.invalidPath(detail ?? "The path was refused.")
        case 403:
            if lowered.contains("outside managed files root") { throw FilesError.outsideRoot }
            throw FilesError.denied(detail)
        case 409:
            if lowered.contains("already exists") { throw FilesError.exists }
            throw FilesError.busy(detail ?? "The file is in use.")
        case 413:
            throw FilesError.tooLarge
        default:
            try ensureSuccess(data, response)
        }
    }
}
