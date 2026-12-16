import AppIntents
import HermesWatchKit

/// One agent a complication can be configured for. The id is the profile name; the look is resolved from the shelf when drawing.
struct AgentEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Agent")
    static let defaultQuery = AgentEntityQuery()

    var id: String
    var title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    init(_ agent: WatchAgent) {
        self.init(id: agent.profile, title: agent.title)
    }
}

/// Reads the agents the Watch app saved into the App Group (`WatchAgentShelf`).
struct AgentEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AgentEntity] {
        let agents = WatchAgentShelf.load()
        return identifiers.compactMap { id in agents.first { $0.profile == id }.map(AgentEntity.init) }
    }

    func suggestedEntities() async throws -> [AgentEntity] {
        WatchAgentShelf.load().map(AgentEntity.init)
    }
}
