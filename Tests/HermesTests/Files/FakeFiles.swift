import Foundation
import HermesCore
import Synchronization

/// Scriptable `FilesServicing` over an in-memory tree. Folders answer like the server's listing (canonical paths, a parent
/// except at the top, the policy), an upload without overwrite meets a file of the same name as `FilesError.exists`, and every
/// call is recorded in `calls`.
final class FakeFiles: FilesServicing {
    struct State {
        var calls: [String] = []
        var policy = FilesPolicy.open
        /// Folder path → entries.
        var folders: [String: [FileEntry]] = ["/": []]
        /// Requested path → canonical path (`/tmp/x` → `/private/tmp/x`).
        var resolved: [String: String] = [:]
        var defaultDirectory = "/"
        var texts: [String: FileText] = [:]
        var listError: (any Error)?
        var errorsByPath: [String: any Error] = [:]
        var uploadErrors: [String: any Error] = [:]
        var downloadBytes = Data("downloaded".utf8)
        /// Held (after the call was recorded) until the gate opens.
        var listGate: AsyncGate?
        var uploadGate: AsyncGate?
        var downloadGate: AsyncGate?
        var uploaded: [(path: String, overwrite: Bool, size: Int)] = []
    }

    let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func calls(prefix: String) -> [String] { calls.filter { $0.hasPrefix(prefix) } }

    func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }

    private func record(_ call: String) { state.withLock { $0.calls.append(call) } }

    /// A folder with `names` (a trailing `/` marks a sub-folder), each file 100 bytes modified at a distinct time.
    func seed(_ path: String, _ names: [String], base: Double = 1_800_000_000) {
        update { state in
            state.folders[path] = names.enumerated().map { index, name in
                let isDirectory = name.hasSuffix("/")
                let clean = isDirectory ? String(name.dropLast()) : name
                return FileEntry(
                    name: clean, path: FilePaths.join(path, clean), isDirectory: isDirectory, size: isDirectory ? nil : 100,
                    modified: Date(timeIntervalSince1970: base + Double(index) * 60),
                    mimeType: isDirectory ? nil : "application/octet-stream"
                )
            }
            for name in names where name.hasSuffix("/") {
                let child = FilePaths.join(path, String(name.dropLast()))
                if state.folders[child] == nil { state.folders[child] = [] }
            }
        }
    }

    func listFiles(path: String?) async throws -> FileListing {
        record("list \(path ?? "-")")
        let (error, gate, snapshot) = state.withLock { ($0.listError, $0.listGate, $0) }
        await gate?.wait()
        if let error { throw error }
        let requested = path ?? snapshot.policy.lockedRoot ?? snapshot.defaultDirectory
        if let error = snapshot.errorsByPath[requested] { throw error }
        let canonical = snapshot.resolved[requested] ?? requested
        guard let entries = state.withLock({ $0.folders[canonical] }) else { throw FilesError.notFound }
        if let root = snapshot.policy.lockedRoot, !snapshot.policy.allows(canonical) { _ = root; throw FilesError.outsideRoot }
        let isTop = FilePaths.isSame(canonical, snapshot.policy.topFolder)
        let parent = isTop ? nil : FilePaths.parent(of: canonical)
        return FileListing(path: canonical, parent: parent, entries: entries, policy: snapshot.policy)
    }

    func defaultDirectory(profile: String?) async throws -> String {
        record("default-cwd \(profile ?? "-")")
        return state.withLock { $0.defaultDirectory }
    }

    func readText(path: String, profile: String?) async throws -> FileText {
        record("read-text \(path)")
        let (text, error) = state.withLock { ($0.texts[path], $0.errorsByPath[path]) }
        if let error { throw error }
        guard let text else { throw FilesError.notFound }
        return text
    }

    func download(
        _ entry: FileEntry, into directory: URL, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> URL {
        record("download \(entry.path)")
        let (gate, bytes, error) = state.withLock { ($0.downloadGate, $0.downloadBytes, $0.errorsByPath[entry.path]) }
        progress(TransferProgress(completed: 0, total: Int64(bytes.count)))
        await gate?.wait()
        try Task.checkCancellation()
        if let error { throw error }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(entry.name)
        try bytes.write(to: url)
        progress(TransferProgress(completed: Int64(bytes.count), total: Int64(bytes.count)))
        return url
    }

    func upload(
        fileAt fileURL: URL, to path: String, overwrite: Bool, progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> FileEntry {
        record("upload \(path) overwrite=\(overwrite)")
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let gate = state.withLock { $0.uploadGate }
        progress(TransferProgress(completed: 0, total: Int64(size)))
        await gate?.wait()
        try Task.checkCancellation()
        let name = FilePaths.name(of: path)
        let folder = FilePaths.parent(of: path) ?? "/"
        let outcome: Result<FileEntry, any Error> = state.withLock { state in
            if let error = state.uploadErrors[name] { return .failure(error) }
            var entries = state.folders[folder] ?? []
            if let existing = entries.firstIndex(where: { $0.name == name }) {
                guard overwrite else { return .failure(FilesError.exists) }
                entries.remove(at: existing)
            }
            let entry = FileEntry(name: name, path: path, isDirectory: false, size: Int64(size), modified: .now, mimeType: nil)
            entries.append(entry)
            state.folders[folder] = entries
            state.uploaded.append((path, overwrite, size))
            return .success(entry)
        }
        progress(TransferProgress(completed: Int64(size), total: Int64(size)))
        return try outcome.get()
    }

    func makeFolder(at path: String) async throws -> FileEntry {
        record("mkdir \(path)")
        let error = state.withLock { $0.errorsByPath[path] }
        if let error { throw error }
        let entry = FileEntry(name: FilePaths.name(of: path), path: path, isDirectory: true, modified: .now)
        state.withLock { state in
            let folder = FilePaths.parent(of: path) ?? "/"
            if !(state.folders[folder] ?? []).contains(where: { $0.path == path }) { state.folders[folder, default: []].append(entry) }
            if state.folders[path] == nil { state.folders[path] = [] }
        }
        return entry
    }
}
