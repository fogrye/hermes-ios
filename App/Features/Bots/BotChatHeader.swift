import HermesChat
import HermesCore
import SwiftUI

extension EnvironmentValues {
    /// The Bots list of the signed-in session: faces, names and roles of agents, for screens that show one.
    @Entry var botsDirectory: BotsViewModel?
}

/// The title of a Bot Chat: the bot's face, name and what it is doing (or its role); a tap opens the agent's page.
struct BotChatHeader: View {
    let model: ChatViewModel
    let bot: BotProfile

    @Environment(\.botsDirectory) private var directory
    @Environment(\.openAgent) private var openAgent

    /// What the Bots list knows now (a rename or a new look shows at once); the pushed snapshot until it is loaded.
    private var current: BotProfile { directory?.bot(named: bot.name) ?? bot }

    var body: some View {
        Button { openAgent(bot.name) } label: {
            HStack(spacing: Theme.Spacing.s) {
                AvatarView(name: current.title, image: directory?.avatar(for: current), look: AvatarLook(current), size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text(current.title)
                        .font(.headline)
                        .fadeTruncation()
                        .lineLimit(1)
                    subtitle
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the agent's page")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityIdentifier("chat.title")
    }

    private var status: BotChatStatus {
        BotChatStatus.of(
            // The composer's mirror flips only when a request appears or goes; reading the transcript here re-ran the
            // header on every streamed batch.
            awaitingInput: model.composer.isAwaitingRequest, running: model.isRunning || current.isWorking
        )
    }

    /// Always one line tall, so the title never moves when the line changes.
    @ViewBuilder private var subtitle: some View {
        HStack(spacing: Theme.Spacing.xs) {
            switch status {
            case .needsInput:
                StatusDot(color: Theme.needsInput, size: 6)
                Text("\(current.title) · waiting for you").foregroundStyle(Theme.waitingInk)
            case .working:
                StatusDot(color: Theme.working, pulsing: true, size: 6)
                WorkingLabel(text: "Working", since: model.composer.turnStartedAt)
            case .idle:
                Text(role ?? model.modelSubtitle ?? " ")
            }
        }
        .font(Font.meta(.caption2))
        .foregroundStyle(Theme.ink3)
        .fadeTruncation()
        .lineLimit(1)
        .accessibilityIdentifier("chat.botStatus")
    }

    private var role: String? {
        (current.meta?.description?.nonEmpty ?? current.description?.nonEmpty)
    }
}

/// "label m:ss" for a running turn: only the timer redraws each second, and its width is reserved for "mm:ss" so the
/// centred line does not move until the turn passes ten minutes. The slot is there from the first frame of the label, also
/// while the start is not known yet (a Bot Chat the list calls working, before its resume says when the turn began), so the
/// timer arrives in place.
struct WorkingLabel: View {
    let text: String
    let since: Date?

    var body: some View {
        HStack(spacing: 0) {
            Text(text).fadeTruncation().lineLimit(1)
            Text(" ")
            ZStack(alignment: .leading) {
                Text("88:88").hidden()
                if let since {
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        Text(ChatFormat.clock(max(0, context.date.timeIntervalSince(since))))
                    }
                }
            }
            .monospacedDigit()
            .fixedSize()
        }
    }
}

/// What a Bot Chat is doing, as its header says it.
enum BotChatStatus: Equatable {
    case idle, working, needsInput

    /// A question waiting for the user wins over a running turn (the turn is blocked on it).
    static func of(awaitingInput: Bool, running: Bool) -> Self {
        if awaitingInput { return .needsInput }
        return running ? .working : .idle
    }
}
