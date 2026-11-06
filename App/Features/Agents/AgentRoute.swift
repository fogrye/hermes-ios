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
    @Entry var openAgent = OpenAgentAction { _ in }
}

/// Opens an agent's page from inside a chat (a Bot Chat's header), pushed onto the stack the chat sits in.
struct OpenAgentAction {
    var perform: @MainActor (_ name: String) -> Void

    @MainActor func callAsFunction(_ name: String) { perform(name) }
}

extension View {
    /// Registers `AgentRoute` navigation for the enclosing stack.
    func agentDestinations(session: AppSession) -> some View {
        navigationDestination(for: AgentRoute.self) { route in
            AgentPageView(model: session.agentPage(named: route.name))
        }
        .memoryDestinations(session: session)
    }
}
