import HermesCore
import SwiftUI
import UIKit

/// One bot (Hermes profile): avatar, name, handle, description, model and last activity.
struct BotRow: View {
    var bot: BotProfile
    var avatar: UIImage?
    var now: Date
    /// The bot's chat waits for the user's approval / clarify answer.
    var awaitingInput = false
    var formatter = RelativeTimeFormatter()

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if isLargeText {
                // Large text: one column, so names wrap at word boundaries instead of mid-word.
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    avatarView
                    details
                    status
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    avatarView
                    details
                    Spacer(minLength: Theme.Spacing.s)
                    status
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

    private var separatorInset: CGFloat { isLargeText ? 0 : RowAvatar.size(base: 48, scale: avatarScale) + Theme.Spacing.m }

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

    private var details: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            if isLargeText {
                Text(bot.title).font(.body.weight(.semibold))
                Text("@\(BotMentions.handle(of: bot))").font(.footnote).foregroundStyle(.secondary)
            } else {
                HStack(spacing: Theme.Spacing.s) {
                    Text(bot.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text("@\(BotMentions.handle(of: bot))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let description = bot.meta?.description.flatMap(nonEmpty) ?? bot.description {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(isLargeText ? 4 : 1)
            }
            if let preview = bot.canonicalSession?.preview?.trimmingCharacters(in: .whitespacesAndNewlines), !preview.isEmpty {
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(isLargeText ? 3 : 1)
                    .accessibilityIdentifier("bot.preview")
            } else if let model = bot.model, !model.isEmpty {
                Text(model)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(isLargeText ? 2 : 1)
            }
        }
    }

    private var status: some View {
        VStack(alignment: isLargeText ? .leading : .trailing, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.xs) {
                if bot.meta?.pinned == true {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Pinned")
                }
                if let lastActive = bot.lastActive {
                    Text(formatter.string(for: lastActive, now: now))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if awaitingInput {
                Text("Needs your input")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bot.awaitingInput")
            } else if bot.isWorking {
                Text("Working")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bot.working")
            }
        }
    }

    private func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }
}
