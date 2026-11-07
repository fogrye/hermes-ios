import SwiftUI

/// Which chat each screen of one tab's navigation stack shows. A `NavigationPath` cannot be read, and chats are pushed from
/// many places (list rows, Bot rows, a run's transcript link, a branch), so every chat screen reports itself here when it is
/// created, with the depth of the stack at that moment. The chat screen's "Forked from X" banner asks the ledger whether
/// X is already in the stack: then it pops back to X instead of pushing a second X on top of the fork it came from (back
/// would lead to the fork again, round and round).
@MainActor
final class ChatStackLedger {
    private struct Entry {
        weak var screen: AnyObject?
        let depth: Int
        let storedID: () -> String?
    }

    private var entries: [Entry] = []
    /// How many screens the stack holds right now (set by the shell, which owns the path).
    var depthOfStack: () -> Int = { 0 }

    /// A chat screen was created: it sits at the top of the stack, at its current depth. Reported once per screen.
    func register(_ screen: AnyObject, storedID: @escaping () -> String?) {
        entries.removeAll { $0.screen == nil }
        guard !entries.contains(where: { $0.screen === screen }) else { return }
        // A screen that replaced another at the same depth (`/new`) takes its place.
        let depth = depthOfStack()
        entries.removeAll { $0.depth >= depth }
        entries.append(Entry(screen: screen, depth: depth, storedID: storedID))
    }

    /// The depth of the screen that shows the stored chat `id` when it lies below the top of the stack (`1` = the first
    /// screen pushed), `nil` when the chat is not in the stack or is the top screen itself.
    func depth(showing id: String) -> Int? {
        let top = depthOfStack()
        return entries.last { entry in
            entry.screen != nil && entry.depth < top && entry.storedID() == id
        }?.depth
    }

    /// How many screens to remove from a stack of `top` screens to land on the one at `depth`.
    nonisolated static func popCount(toDepth depth: Int, from top: Int) -> Int {
        max(top - depth, 0)
    }
}

extension EnvironmentValues {
    /// The ledger of the navigation stack the screen sits in.
    @Entry var chatStack: ChatStackLedger?
}
