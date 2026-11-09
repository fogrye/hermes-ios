import CryptoKit
import Foundation
import HermesMarkdown

/// The box of a rendered formula in CSS px at `MathRenderer.referenceFontSize`: what a view needs to reserve its place
/// before the picture exists. `baseline` is the distance from the top to the text baseline.
struct MathMetrics: Hashable, Sendable, Codable {
    var width: Double
    var height: Double
    var baseline: Double
}

extension MathSpan {
    /// Stable identity of a rendering: a digest of the TeX source and its style, versioned by `MathStore.version`.
    var cacheKey: String {
        let digest = SHA256.hash(data: Data("\(MathStore.version)|\(display ? "d" : "i")|\(source)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// What the renderer has drawn so far, on disk: one template PNG per formula and an index of their boxes, under
/// `Caches/HermesMath/<version>/`. The index is small (a few dozen bytes per formula) and read once, synchronously, so
/// a row that shows a known formula can reserve its exact box in the very first frame; the PNG itself is read off the
/// main actor when the picture is first needed. Used on the main actor only.
@MainActor
final class MathStore {
    /// Bump when the page, KaTeX or the measuring change: older renderings are then ignored (and swept).
    nonisolated static let version = "v17"
    /// More entries than this at load time: the least recently used are dropped.
    nonisolated static let maxEntries = 4000

    private struct Entry: Codable {
        var metrics: MathMetrics
        var lastUsed: TimeInterval
    }

    private let directory: URL
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var indexWriteScheduled = false

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "HermesMath", directoryHint: .isDirectory)
        self.directory = base.appending(path: Self.version, directoryHint: .isDirectory)
    }

    private var indexURL: URL { directory.appending(path: "index.json") }

    nonisolated func imageURL(forKey key: String) -> URL { directory.appending(path: "\(key).png") }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
        entries = decoded
        if entries.count > Self.maxEntries {
            let keep = entries.sorted { $0.value.lastUsed > $1.value.lastUsed }.prefix(Self.maxEntries * 3 / 4)
            let dropped = Set(entries.keys).subtracting(keep.map(\.key))
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            let urls = dropped.map { imageURL(forKey: $0) }
            Task.detached(priority: .utility) { for url in urls { try? FileManager.default.removeItem(at: url) } }
            scheduleIndexWrite()
        }
    }

    func metrics(forKey key: String) -> MathMetrics? {
        loadIfNeeded()
        return entries[key]?.metrics
    }

    func touch(_ key: String) {
        guard entries[key] != nil else { return }
        entries[key]?.lastUsed = Date().timeIntervalSince1970
    }

    /// Records a rendering and writes its picture and the index off the main actor.
    func save(key: String, metrics: MathMetrics, png: Data) {
        loadIfNeeded()
        entries[key] = Entry(metrics: metrics, lastUsed: Date().timeIntervalSince1970)
        let directory = directory
        let url = imageURL(forKey: key)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? png.write(to: url, options: .atomic)
        }
        scheduleIndexWrite()
    }

    private func scheduleIndexWrite() {
        guard !indexWriteScheduled else { return }
        indexWriteScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.writeIndex()
        }
    }

    private func writeIndex() {
        indexWriteScheduled = false
        guard let data = try? JSONEncoder().encode(entries) else { return }
        let directory = directory
        let url = indexURL
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
