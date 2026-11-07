import CryptoKit
import Foundation
import HermesCore

/// One chat's last message as kept between launches, with what the chat list said about the chat when it was read: a
/// later launch shows the preview in the very first frame of the row and refetches only a chat whose answer differs.
nonisolated struct PersistedPreview: Codable, Equatable, Sendable {
    var key: SessionKey
    var text: String
    var fromUser: Bool
    var lastActive: Date?
    var messageCount: Int
}

/// The previews of one server in a small JSON file under Caches (bounded, replaceable: losing it only means the rows
/// fill in once the transcripts are fetched). Reading and writing never run on the main actor.
nonisolated struct ChatPreviewPersistence: Sendable {
    /// Newest entries kept; the chat list rarely holds more rows than a page or two.
    static let limit = 300

    let url: URL?

    init(server: String, directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let digest = SHA256.hash(data: Data(server.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        url = base?.appendingPathComponent("ChatPreviews", isDirectory: true).appendingPathComponent("\(digest).json")
    }

    func load() -> [PersistedPreview] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PersistedPreview].self, from: data)) ?? []
    }

    func save(_ entries: [PersistedPreview]) {
        guard let url else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(Array(entries.prefix(Self.limit))) else { return }
        try? data.write(to: url, options: .atomic)
    }

    func erase() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
