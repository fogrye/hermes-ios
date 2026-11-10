import Foundation

/// One value a list (Chats, Schedules, the chat previews, the project tree) showed when the last launch saw it, as a JSON
/// file in the server's cache directory (`ServerCache`): the next cold start draws its loading state from it (the same
/// rows, sections and line counts, redacted), so the answer replaces it in place and nothing moves. Replaceable: losing
/// the file only means the loading state falls back to sample rows. Reads happen once, when the model is made; writes
/// are encoded and written by the server's serial writer, off the main actor, and are ordered.
nonisolated struct ListSnapshotPersistence<Value: Codable & Sendable>: Sendable {
    let name: String
    let cache: ServerCache

    init(name: String, cache: ServerCache) {
        self.name = name
        self.cache = cache
    }

    init(name: String, server: String, directory: URL? = nil) {
        self.init(name: name, cache: ServerCache(server: server, directory: directory))
    }

    var url: URL? { cache.url("\(name).json") }

    func load() -> Value? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    /// Queues `value` for writing; the task finishes when the file is written (or the write was superseded).
    @discardableResult
    func save(_ value: Value) -> Task<Void, Never> {
        let file = "\(name).json"
        return cache.perform(name) { directory in
            guard let data = try? JSONEncoder().encode(value) else { return }
            ServerCache.write(data, to: directory.appendingPathComponent(file))
        }
    }

    @discardableResult
    func erase() -> Task<Void, Never> {
        let file = "\(name).json"
        return cache.perform(name) { directory in
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }
}
