import HermesChat
import HermesCore
import SwiftUI

extension EnvironmentValues {
    /// The Bots list of the signed-in session: faces, names and roles of agents, for screens that show one.
    @Entry var botsDirectory: BotsViewModel?
}

/// The title of a Bot Chat: the bot's face and name and, while it matters, its state (the same header as every chat); a tap
/// on either opens the agent's page.
struct BotChatHeader: View {
    let model: ChatViewModel
    let bot: BotProfile

    @Environment(\.botsDirectory) private var directory
    @Environment(\.openAgent) private var openAgent
    @Environment(\.connectionStatus) private var connectionStatus

    /// What the Bots list knows now (a rename or a new look shows at once); the pushed snapshot until it is loaded.
    private var current: BotProfile { directory?.bot(named: bot.name) ?? bot }

    var body: some View {
        let name = bot.name
        let open = openAgent
        let profile = current
        let image = directory?.avatar(for: profile)
        ChatHeaderView(
            title: profile.title, state: state,
            titleAction: { open(name) }, titleHint: "Opens the agent's page",
            leadIsSpoken: false, leadAction: { open(name) },
            lead: { size in AvatarView(name: profile.title, image: image, look: AvatarLook(profile), size: size) }
        )
    }

    /// The composer's mirror flips only when a request appears or goes; reading the transcript here re-ran the header on every
    /// streamed batch.
    private var state: ChatHeaderState {
        .of(
            awaitingInput: model.composer.isAwaitingRequest, running: model.isRunningMirror || current.isWorking,
            since: model.composer.turnStartedAt, connection: connectionStatus?.display,
            agents: model.controls.agents.activeCount
        )
    }
}
