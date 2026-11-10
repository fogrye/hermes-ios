import Foundation
import HermesCore

/// One chat's last message as kept between launches, with what the chat list said about the chat when it was read: a
/// later launch shows the preview in the very first frame of the row and refetches only a chat whose answer differs.
/// Kept in the server's cache (`ListSnapshotPersistence<[PersistedPreview]>`, bounded with `bounded(_:)`).
nonisolated struct PersistedPreview: Codable, Equatable, Sendable {
    var key: SessionKey
    var text: String
    var fromUser: Bool
    var lastActive: Date?
    var messageCount: Int

    /// Newest entries kept; the chat list rarely holds more rows than a page or two.
    static let limit = 300

    /// The `limit` most recently active entries (those without a date last), in a stable order.
    static func bounded(_ entries: [Self]) -> [Self] {
        guard entries.count > limit else { return entries }
        let newest = entries.sorted {
            switch ($0.lastActive, $1.lastActive) {
            case let (lhs?, rhs?) where lhs != rhs: lhs > rhs
            case (_?, nil): true
            case (nil, _?): false
            default: ($0.key.profile, $0.key.id) < ($1.key.profile, $1.key.id)
            }
        }
        return Array(newest.prefix(limit))
    }
}
