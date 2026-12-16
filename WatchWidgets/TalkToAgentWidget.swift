import AppIntents
import HermesWatchKit
import SwiftUI
import WidgetKit

/// "Talk to <agent>": one complication per agent, configured in the face editor.
struct TalkToAgentIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Talk to agent"
    static let description = IntentDescription("Start a voice chat with an agent.")

    @Parameter(title: "Agent")
    var agent: AgentEntity?

    init() {}

    init(agent: AgentEntity?) {
        self.agent = agent
    }
}

struct TalkToAgentEntry: TimelineEntry {
    let date: Date
    /// `nil` = Hermes itself (nothing configured, or the agent left the shelf): opens the agent for new chats.
    let profile: String?
    let title: String
    let look: AgentLook

    static let hermes = Self(
        date: .now, profile: nil, title: "Hermes",
        look: AgentLook(seed: "hermes", name: "Hermes", isHermes: true))

    init(date: Date = .now, profile: String?, title: String, look: AgentLook) {
        self.date = date
        self.profile = profile
        self.title = title
        self.look = look
    }

    init(agent: WatchAgent) {
        self.init(profile: agent.profile, title: agent.title, look: agent.look)
    }
}

struct TalkToAgentProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TalkToAgentEntry { .hermes }

    func snapshot(for configuration: TalkToAgentIntent, in context: Context) async -> TalkToAgentEntry {
        entry(for: configuration)
    }

    /// The app reloads timelines when the agents change, so one entry that never expires is enough.
    func timeline(for configuration: TalkToAgentIntent, in context: Context) async -> Timeline<TalkToAgentEntry> {
        Timeline(entries: [entry(for: configuration)], policy: .never)
    }

    /// One ready-made complication per saved agent, offered in the face editor.
    func recommendations() -> [AppIntentRecommendation<TalkToAgentIntent>] {
        let agents = WatchAgentShelf.load()
        guard !agents.isEmpty else {
            return [AppIntentRecommendation(intent: TalkToAgentIntent(), description: Text(verbatim: "Talk to Hermes"))]
        }
        return agents.map { agent in
            AppIntentRecommendation(
                intent: TalkToAgentIntent(agent: AgentEntity(agent)),
                description: Text(verbatim: "Talk to \(agent.title)"))
        }
    }

    private func entry(for configuration: TalkToAgentIntent) -> TalkToAgentEntry {
        guard let id = configuration.agent?.id,
              let agent = WatchAgentShelf.load().first(where: { $0.profile == id })
        else { return .hermes }
        return TalkToAgentEntry(agent: agent)
    }
}

struct TalkToAgentWidget: Widget {
    static let kind = "TalkToAgentWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: TalkToAgentIntent.self, provider: TalkToAgentProvider()) { entry in
            TalkToAgentView(entry: entry)
                .widgetURL(WatchVoiceLink.url(profile: entry.profile))
                .containerBackground(for: .widget) { Color(hex: "#141416") }
        }
        .configurationDisplayName("Talk to agent")
        .description("Start a voice chat with an agent.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular])
    }
}

struct TalkToAgentView: View {
    let entry: TalkToAgentEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryRectangular: rectangular
        default: circular
        }
    }

    private var rectangular: some View {
        HStack(spacing: 10) {
            AgentAvatarView(look: entry.look, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("HERMES")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.44)
                    .foregroundStyle(WatchTheme.amber)
                    .widgetAccentable()
                Text("Talk to \(entry.title)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(WatchTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
    }

    private var circular: some View {
        AgentAvatarView(look: entry.look, size: 32)
            .padding(5)
            .overlay {
                Circle()
                    .strokeBorder(ringColor, lineWidth: 2)
                    .widgetAccentable()
            }
    }

    private var ringColor: Color {
        if !entry.look.isHermes, let hex = entry.look.colorHex { return Color(hex: hex) }
        return WatchTheme.amber
    }
}
