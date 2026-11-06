import HermesCore
import SwiftUI

/// Navigation value of an agent's memory screen (the profile name).
struct MemoryRoute: Hashable {
    let name: String
}

extension MemoryFile {
    var title: String { self == .memory ? "Agent Notes" : "About You" }

    var summary: String {
        self == .memory
            ? "What the agent has learned about its work and your setup."
            : "What the agent knows about you."
    }
}

extension View {
    /// Registers `MemoryRoute` navigation for the enclosing stack.
    func memoryDestinations(session: AppSession) -> some View {
        navigationDestination(for: MemoryRoute.self) { route in
            MemoryView(
                model: session.memoryModel(for: route.name),
                agentTitle: session.bots.bot(named: route.name)?.title ?? route.name
            )
        }
    }
}
