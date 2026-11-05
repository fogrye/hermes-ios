import Foundation
import HermesCore

/// Writes an agent's look (`ui_meta["hermes-bots"]`) the way Desktop does: read what the server holds now, merge the
/// change into it (keys other clients wrote stay), send it with the revision it was read at, and read again when another
/// writer got in between. The server swallows `ui_meta` failures into `applied.ui_meta`, so the answer is always checked.
struct BotMetaWriter {
    enum Outcome: Equatable {
        case saved
        /// The server answered but did not store the change.
        case rejected
        /// Every attempt met a newer revision.
        case conflicted
    }

    static let key = "hermes-bots"

    let gateway: any GatewayServicing
    var attempts = 3

    /// Merges `changes` (`.null` removes a key) into the agent's `hermes-bots` object.
    func write(profile: String, changes: [String: JSONValue]) async throws -> Outcome {
        for _ in 0..<attempts {
            let rows = try await gateway.listBots()
            guard let bot = rows.first(where: { $0.name == profile }) else { throw DashboardError.notFound }
            let merged = BotMetaDocument.merged(existing: bot.rawMeta, changes: changes)
            let result = try await gateway.configureProfile(
                name: profile,
                changes: ProfileChanges(
                    uiMeta: [Self.key: merged],
                    uiMetaExpectedRevisions: bot.metaRevision.map { [Self.key: $0] }
                )
            )
            if !result.applied.uiMetaConflicts.isEmpty { continue }
            return result.applied.uiMeta == true ? .saved : .rejected
        }
        return .conflicted
    }
}
