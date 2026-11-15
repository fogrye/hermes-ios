import HermesCore
import SwiftUI

/// Settings → Agents: every agent as a row (each opens its own page) and "New Agent". Rows of the same height stand in
/// until the list is known.
struct AgentsListView: View {
    var bots: BotsViewModel
    @Environment(\.newAgent) private var newAgent

    var body: some View {
        ScrollView {
            GraphiteGroup(footer: "Agents are specialists with their own model, skills and instructions.") {
                if bots.bots.isEmpty {
                    placeholders
                } else {
                    ForEach(SettingsView.ordered(bots.bots)) { bot in
                        NavigationLink(value: AgentRoute(name: bot.name)) {
                            AgentSettingsRow(bot: bot, avatar: bots.avatar(for: bot))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("agent.row.\(bot.name)")
                    }
                }
                Button { newAgent() } label: {
                    GraphiteRow(title: "New Agent") {
                        Image(systemName: "plus").font(.system(size: 14, weight: .heavy)).foregroundStyle(Theme.ink2)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agents.new")
            }
            .frame(maxWidth: Theme.Layout.columnWidth)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.ground)
        .navigationTitle("Agents")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The agents the last launch saw (two samples on a first launch), redacted.
    @ViewBuilder private var placeholders: some View {
        let known = SettingsView.ordered(bots.lastLaunchBots)
        let agents = known.isEmpty
            ? [BotProfile(name: "default", model: "claude-sonnet", isDefault: true), BotProfile(name: "agent", displayName: "Agent name")]
            : known
        ForEach(agents) { bot in
            AgentSettingsRow(bot: bot, avatar: nil, placeholder: true)
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
        }
    }
}

/// One agent: avatar, name (the default one is "Hermes (Default)"), handle and model, and a chevron.
struct AgentSettingsRow: View {
    let bot: BotProfile
    let avatar: UIImage?
    var placeholder = false
    @ScaledMetric(relativeTo: .headline) private var size = 44

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            if placeholder {
                AvatarView(badge: .placeholderAvatar, size: size)
            } else {
                AvatarView(name: bot.title, image: avatar, look: AvatarLook(bot), size: size)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(bot.isDefault ? "\(bot.title) (Default)" : bot.title).font(.headline).fadeTruncation().lineLimit(1)
                Text(subtitle).font(Font.meta(.footnote)).foregroundStyle(Theme.ink3).fadeTruncation().lineLimit(1)
            }
            Spacer(minLength: 0)
            GraphiteChevron()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = ["@\(BotMentions.handle(of: bot))"]
        if let model = bot.model, !model.isEmpty { parts.append(ModelDisplayName.displayName(model)) }
        if bot.meta?.hidden == true { parts.append("Hidden") }
        return parts.joined(separator: " · ")
    }
}
