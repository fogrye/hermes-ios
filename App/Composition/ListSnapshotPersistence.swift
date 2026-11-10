import CryptoKit
import Foundation

/// The rows a content list (Chats, Schedules) showed when the last launch saw it, in a JSON file under Caches per server
/// and list: the next cold start draws its loading state from them (the same rows, sections and line counts, redacted),
/// so the answer replaces them in place and nothing moves. Replaceable: losing the file only means the loading state
/// falls back to sample rows. Reads happen once, when the list's model is made; writes run off the main actor.
nonisolated struct ListSnapshotPersistence<Value: Codable & Sendable>: Sendable {
    let url: URL?

    init(name: String, server: String, directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let digest = SHA256.hash(data: Data(server.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        url = base?.appendingPathComponent("ListSnapshots", isDirectory: true).appendingPathComponent("\(name)-\(digest).json")
    }

    func load() -> Value? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    func save(_ value: Value) {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Writes `value` on a background thread.
    @concurrent func saveInBackground(_ value: Value) async {
        save(value)
    }

    func erase() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
