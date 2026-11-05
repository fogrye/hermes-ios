import SwiftUI

/// Navigation value of an agent's page (the profile name).
struct AgentRoute: Hashable {
    let name: String
}

extension View {
    /// Registers `AgentRoute` navigation for the enclosing stack.
    func agentDestinations(session: AppSession) -> some View {
        navigationDestination(for: AgentRoute.self) { route in
            AgentPageView(model: session.agentPage(named: route.name))
        }
    }
}
