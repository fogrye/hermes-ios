import HermesCore
import SwiftUI
import UIKit

/// One bot (Hermes profile), laid out like the chat rows: avatar with its status, the name with the handle and the time
/// of its last activity on one line, then the description and the newest message, one line each, and the pin on the
/// trailing edge. A row has only the lines it has something for.
struct BotRow: View {
    var bot: BotProfile
    var avatar: UIImage?
    var now: Date
    /// The bot's chat waits for the user's approval / clarify answer.
    var awaitingInput = false
    var formatter = RelativeTimeFormatter()

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    /// One line of the second row: the pin is centered on it.
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if isLargeText {
                // Large text: one column, so names wrap at word boundaries instead of mid-word.
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    HStack(alignment: .center) {
                        avatarView
                        Spacer(minLength: Theme.Spacing.s)
                        timeText
                        pin
                    }
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(bot.title).font(.body.weight(.semibold))
                        Text(handle).font(.subheadline).foregroundStyle(.secondary)
                        lines(lineLimit: 4)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    avatarView
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            Text(bot.title)
                                .font(.body.weight(.semibold))
                                .lineLimit(1)
                            Text(handle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .layoutPriority(-1)
                            Spacer(minLength: 0)
                            timeText
                        }
                        if hasLines || bot.meta?.pinned == true {
                            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                                lines(lineLimit: 1).frame(maxWidth: .infinity, alignment: .leading)
                                pin.frame(height: lineHeight)
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        // The separator starts at the name column, whatever the avatar carries: left to itself the list puts it under the
        // first text it finds, so a row whose avatar holds initials or an emoji gets a different inset than one with a picture.
        .alignmentGuide(.listRowSeparatorLeading) { [inset = separatorInset] _ in inset }
    }

    private var separatorInset: CGFloat { isLargeText ? 0 : RowAvatar.separatorInset(scale: avatarScale) }

    private var handle: String { "@\(BotMentions.handle(of: bot))" }

    private var avatarView: some View {
        let look = AvatarLook(bot)
        return RowAvatar(
            badge: AgentBadge(
                name: bot.title, image: avatar, color: look.color, shape: look.shape, emoji: look.emoji, seed: look.seed,
                hasPhoto: look.hasPhoto
            ),
            status: awaitingInput ? .needsInput : (bot.isWorking ? .working : nil)
        )
    }

    // MARK: Lines

    private var description: String? {
        bot.meta?.description.flatMap(nonEmpty) ?? bot.description.flatMap(nonEmpty)
    }

    private var preview: String? {
        bot.canonicalSession?.preview.map(ChatPreview.plainText(fromMarkdown:)).flatMap(nonEmpty)
    }

    private var model: String? { bot.model.flatMap(nonEmpty) }

    /// What the bot's chat is doing or last said; the model only for a bot with nothing else to show.
    private var hasActivityLine: Bool {
        awaitingInput || bot.isWorking || preview != nil || (description == nil && model != nil)
    }

    private var hasLines: Bool { description != nil || hasActivityLine }

    @ViewBuilder private func lines(lineLimit: Int) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            if let description {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(lineLimit)
            }
            if awaitingInput {
                Text("Waiting for your answer")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(lineLimit)
                    .accessibilityIdentifier("bot.awaitingInput")
            } else if bot.isWorking {
                Text("Working…")
                    .font(.footnote)
                    .foregroundStyle(Theme.working)
                    .lineLimit(1)
                    .accessibilityIdentifier("bot.working")
            } else if let preview {
                Text(preview)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(lineLimit)
                    .accessibilityIdentifier("bot.preview")
            } else if description == nil, let model {
                Text(model)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(lineLimit)
            }
        }
    }

    @ViewBuilder private var timeText: some View {
        if let lastActive = bot.lastActive {
            Text(formatter.string(for: lastActive, now: now))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    @ViewBuilder private var pin: some View {
        if bot.meta?.pinned == true {
            Image(systemName: "pin.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(35))
                .accessibilityLabel("Pinned")
        }
    }

    private func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }
}
