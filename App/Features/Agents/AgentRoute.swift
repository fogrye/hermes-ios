import SwiftUI

/// Navigation value of an agent's page (the profile name).
struct AgentRoute: Hashable {
    let name: String
}

/// Why the New Agent sheet is open: a fresh agent, or a copy of `cloneFrom`.
struct NewAgentSeed: Identifiable {
    let id = UUID()
    let cloneFrom: String?
}

/// Opens the New Agent sheet, from any tab: fresh, or as a copy of `cloneFrom` ("Duplicate").
struct NewAgentAction {
    var perform: @MainActor (_ cloneFrom: String?) -> Void

    @MainActor func callAsFunction(cloneFrom: String? = nil) { perform(cloneFrom) }
}

extension EnvironmentValues {
    @Entry var newAgent = NewAgentAction { _ in }
}

extension View {
    /// Registers `AgentRoute` navigation for the enclosing stack.
    func agentDestinations(session: AppSession) -> some View {
        navigationDestination(for: AgentRoute.self) { route in
            AgentPageView(model: session.agentPage(named: route.name))
        }
    }
}
        .memoryDestinations(session: session)
