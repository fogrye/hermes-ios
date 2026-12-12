import CryptoKit
import Foundation
import HermesCore
import UIKit

/// What a row needs to draw an agent's avatar: its title and the look fields of `ui_meta["hermes-bots"]` that decide
/// shape, color and glyph. The Bots list keeps one per agent between launches (`AgentLookPersistence`), so the first frame
/// of Chats, Bots and Schedules draws the final avatar instead of a generic one that morphs once `profiles.list` answers.
nonisolated struct AgentLookSnapshot: Codable, Equatable, Sendable {
    var name: String
    /// What every list calls the agent ("Hermes" for the default one).
    var title: String
    var isDefault: Bool
    /// The stored shape string (`circle`, `blobatar:ab12:organic`, …); `nil`: the shape Desktop derives from the name.
    var shape: String?
    /// The stored CSS color; `nil`: the color derived from the name (violet for an uncustomised default agent).
    var color: String?
    var emoji: String?
    /// Desktop's flag for a hand-made look (the default agent is violet only while it is not).
    var custom: Bool
    /// The agent has a picture, loaded or not: it is drawn alone in a rounded square.
    var hasPhoto: Bool

    init(
        name: String,
        title: String,
        isDefault: Bool = false,
        shape: String? = nil,
        color: String? = nil,
        emoji: String? = nil,
        custom: Bool = false,
        hasPhoto: Bool = false
    ) {
        self.name = name
        self.title = title
        self.isDefault = isDefault
        self.shape = shape
        self.color = color
        self.emoji = emoji
        self.custom = custom
        self.hasPhoto = hasPhoto
    }

    init(_ bot: BotProfile) {
        let meta = bot.meta
        self.init(
            name: bot.name, title: bot.title, isDefault: bot.isDefault, shape: meta?.shape, color: meta?.color, emoji: meta?.emoji,
            custom: meta?.custom == true, hasPhoto: bot.hasAvatar && meta?.imageKind != "shape" || meta?.image != nil
        )
    }
}

/// What an agent's Bots row held besides its look: the texts that decide its line counts, and what orders and files it.
/// The roster keeps one per agent, so the next launch's loading state draws the same rows, in the same sections and order
/// with the same heights (redacted), and the answer replaces them in place.
nonisolated struct BotRowSnapshot: Codable, Equatable, Sendable {
    var name: String
    var description: String?
    var model: String?
    /// The bot chat's registry id, the live session it resolves to (the compression tip, which is the one the chat opens and
    /// is cached under), its newest message and its time. A roster written before `resolvedSessionID` existed has none: the
    /// registry id stands in until the next list load writes it.
    var sessionID: String?
    var resolvedSessionID: String?
    var preview: String?
    var lastActive: Date?
    var created: Double?
    var pinned = false
    var hidden = false
    var sectionID: String?
    var sectionName: String?

    init(_ bot: BotProfile) {
        name = bot.name
        description = [bot.meta?.description, bot.description].compactMap { $0 }.first { !$0.isEmpty }
        model = bot.model
        sessionID = bot.canonicalSession?.id
        resolvedSessionID = bot.canonicalSession?.resolvedID
        preview = bot.canonicalSession?.preview
        lastActive = bot.lastActive
        created = bot.meta?.created
        pinned = bot.meta?.pinned ?? false
        hidden = bot.meta?.hidden ?? false
        sectionID = bot.meta?.sectionID
        sectionName = bot.meta?.sectionName
    }

    /// The agent as its row draws it, with the look the roster kept for it.
    func profile(look: AgentLookSnapshot?) -> BotProfile {
        BotProfile(
            name: name, displayName: look?.title, description: description, model: model, isDefault: look?.isDefault ?? false,
            lastSession: sessionID == nil ? lastActive.map { BotSessionRef(id: "", lastActive: $0) } : nil,
            canonicalSession: sessionID.map {
                BotSessionRef(id: $0, resolvedID: resolvedSessionID, preview: preview, lastActive: lastActive)
            },
            meta: BotMeta(pinned: pinned, hidden: hidden, sectionID: sectionID, sectionName: sectionName, created: created)
        )
    }
}

/// The agent roster of one server as it was last seen, kept in a small JSON file next to the downsampled pictures of the
/// agents that have one, in `AgentLooks/` of the server's cache directory (`ServerCache`; bounded, replaceable: losing it
/// only means avatars settle once the Bots list loads, as on a first launch). Read once and synchronously when the Bots
/// list is created, so the first frame already has the final look; written by the server's serial writer, off the main
/// actor. Writes are incremental (a picture is written once), so the caller issues them one after the other.
nonisolated struct AgentLookPersistence: Sendable {
    /// Agents remembered per server, and how many of them keep a picture (a 256 px PNG of at most `maxPhotoBytes`).
    static let maxAgents = 64
    static let maxPhotos = 16
    static let maxPhotoBytes = 400_000
    static let version = 1

    /// A picture on disk: the file and the digest of the source bytes it was decoded from, so the same bytes arriving
    /// from the server later are recognised and nothing is decoded or swapped.
    struct Photo: Codable, Equatable, Sendable {
        var file: String
        var digest: String
    }

    struct Roster: Codable, Equatable, Sendable {
        var version = AgentLookPersistence.version
        var agents: [AgentLookSnapshot] = []
        var photos: [String: Photo] = [:]
        /// Agents whose server-side picture is Desktop's raster of a generated face, not a photo (they are drawn from
        /// their look), so a launch does not first take them for photos.
        var faceRasters: [String] = []
        /// Every agent's row as the Bots list last drew it, in roster order (`nil` in a roster written before rows were kept).
        var rows: [BotRowSnapshot]?
    }

    struct Stored: Sendable {
        var roster = Roster()
        /// The encoded thumbnail of every picture still on disk, by agent name.
        var photoData: [String: Data] = [:]
    }

    let cache: ServerCache

    init(cache: ServerCache) {
        self.cache = cache
    }

    init(server: String, directory: URL? = nil) {
        self.init(cache: ServerCache(server: server, directory: directory))
    }

    /// `AgentLooks/` in the server's cache directory.
    var directory: URL? { cache.url("AgentLooks") }

    private var rosterURL: URL? { directory?.appendingPathComponent("roster.json") }

    func load() -> Stored {
        guard let directory, let rosterURL, let data = try? Data(contentsOf: rosterURL),
              let roster = try? JSONDecoder().decode(Roster.self, from: data), roster.version == Self.version
        else { return Stored() }
        var stored = Stored(roster: roster)
        for (name, photo) in roster.photos.sorted(by: { $0.key < $1.key }).prefix(Self.maxPhotos) {
            let url = directory.appendingPathComponent(photo.file)
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            stored.photoData[name] = bytes
        }
        stored.roster.photos = stored.roster.photos.filter { stored.photoData[$0.key] != nil }
        return stored
    }

    /// Queues the roster (capped) and the thumbnails in `photos` (encoded bytes by agent name) for writing by the
    /// server's serial writer, which also removes every file the roster does not refer to.
    @discardableResult
    func save(_ roster: Roster, writing photos: [String: Data]) -> Task<Void, Never> {
        cache.perform("AgentLooks") { Self.write(roster, photos: photos, to: $0.appendingPathComponent("AgentLooks", isDirectory: true)) }
    }

    private static func write(_ roster: Roster, photos: [String: Data], to directory: URL) {
        let rosterURL = directory.appendingPathComponent("roster.json")
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var stored = roster
        stored.agents = Array(stored.agents.prefix(Self.maxAgents))
        for (name, data) in photos {
            guard let photo = stored.photos[name] else { continue }
            let url = directory.appendingPathComponent(photo.file)
            // A thumbnail over the cap is not kept, and never leaves an older picture behind under the new digest.
            if data.count <= Self.maxPhotoBytes { try? data.write(to: url, options: .atomic) } else { try? fileManager.removeItem(at: url) }
        }
        stored.photos = stored.photos.filter { fileManager.fileExists(atPath: directory.appendingPathComponent($0.value.file).path) }
        if stored.photos.count > Self.maxPhotos {
            let first = stored.photos.sorted { $0.key < $1.key }.prefix(Self.maxPhotos)
            stored.photos = Dictionary(uniqueKeysWithValues: first.map { ($0.key, $0.value) })
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: rosterURL, options: .atomic)
        let kept = Set(stored.photos.values.map(\.file) + [rosterURL.lastPathComponent])
        for file in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [] where !kept.contains(file) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    @discardableResult
    func erase() -> Task<Void, Never> {
        cache.perform("AgentLooks") { try? FileManager.default.removeItem(at: $0.appendingPathComponent("AgentLooks", isDirectory: true)) }
    }

    /// The file name of an agent's thumbnail (the name itself never becomes a path component).
    static func photoFile(for name: String) -> String {
        SHA256.hash(data: Data(name.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() + ".png"
    }

    /// Identifies the source bytes of a picture.
    static func digest(of data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The thumbnail as stored: PNG keeps transparency (an avatar is drawn over the row's own background).
    static func encode(_ image: UIImage) -> Data? { image.pngData() }
}
