import HermesCore
import SwiftUI
import UIKit

/// The line counts that decide a bot row's height. Worked out once from what is known when the row is drawn and then kept
/// while it is on screen (`RowShapes`): a message or description that arrives later changes text, not the number of lines.
struct BotRowShape: Equatable {
    /// Lines of the description; 0 for a bot without one.
    var description = 0
    /// Lines of what the bot's chat is doing or last said; 0 when there was nothing to say.
    var activity = 0

    var isEmpty: Bool { description == 0 && activity == 0 }
}

/// One bot (Hermes profile), laid out like the chat rows: avatar with its status, the name with the handle and the time
/// of its last activity on one line, then the description and the newest message, one line each, and the pin on the
/// trailing edge. A row has only the lines it has something for.
struct BotRow: View {
    var bot: BotProfile
    @Environment(\.listWidth) private var listWidth
    var avatar: UIImage?
    var now: Date
    /// The bot's chat waits for the user's approval / clarify answer.
    var awaitingInput = false
    /// The bot's chat runs a turn now: the gateway's live status, or the profile's `worker_session` while it cannot say.
    var isWorking = false
    /// Keeps the row's line counts while it is on screen, so a message that arrives late changes text, not height.
    /// Without one the row is laid out for what it holds. Not part of what the row shows (a reference).
    var shapes: RowShapes<String, BotRowShape>?
    /// A sample row of a placeholder list: its avatar is the neutral one, whatever the sample's name would draw.
    var placeholder = false
    var formatter = RelativeTimeFormatter()

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    /// One line of the second row: the pin is centered on it.
    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let shape = shape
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
                        Text(bot.title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                        lines(shape)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    avatarView
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            Text(bot.title)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                                .fadeTruncation()
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            timeText
                            // A row without lines under the name carries its pin here: the pin never adds a line of its own.
                            if shape.isEmpty { pin }
                        }
                        if !shape.isEmpty {
                            HStack(alignment: .top, spacing: Theme.Spacing.s) {
                                lines(shape).frame(maxWidth: .infinity, alignment: .leading)
                                if bot.meta?.pinned == true { pin.frame(height: lineHeight) }
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .onAppear { shapes?.appeared(bot.name, size: dynamicTypeSize) }
        .onDisappear { shapes?.disappeared(bot.name, size: dynamicTypeSize) }
    }

    private var avatarView: some View {
        let look = AvatarLook(bot)
        return RowAvatar(
            badge: placeholder ? .placeholderAvatar : AgentBadge(
                name: bot.title, image: avatar, color: look.color, shape: look.shape, emoji: look.emoji, seed: look.seed,
                hasPhoto: look.hasPhoto, isHermes: look.isHermes
            ),
            status: awaitingInput ? .needsInput : (isWorking ? .working : nil),
            baseSize: 44
        )
    }

    // MARK: Lines

    private var description: String? {
        bot.meta?.description.flatMap(nonEmpty) ?? bot.description.flatMap(nonEmpty)
    }

    private var preview: String? {
        bot.canonicalSession?.preview.map { ChatPreview.plainText(fromMarkdown: ChatPreview.friendly($0)) }.flatMap(nonEmpty)
    }

    private var model: String? { bot.model.flatMap(nonEmpty) }

    // MARK: Shape

    /// The row's line counts: the ones it is pinned to while on screen, else those of what it holds now.
    private var shape: BotRowShape {
        guard let shapes else { return idealShape }
        return shapes.shape(for: bot.name, size: dynamicTypeSize) { idealShape }
    }

    /// The lines the row needs for what is known now: one per slot, up to four of each at accessibility sizes.
    private var idealShape: BotRowShape {
        let limit = isLargeText ? 4 : 1
        func count(_ text: String?, _ font: UIFont) -> Int {
            _ = listWidth
            guard let text else { return 0 }
            return limit == 1 ? 1 : RowText.lines(text, font: font, width: RowText.rowWidth, limit: limit)
        }
        let activity: Int
        if awaitingInput || isWorking {
            activity = 1
        } else if let preview {
            activity = count(preview, RowText.footnote())
        } else if description == nil, let model {
            activity = count(model, RowText.footnote())
        } else {
            activity = 0
        }
        return BotRowShape(description: count(description, RowText.subheadline()), activity: activity)
    }

    /// The description and the activity line, each with the lines of its slot (a slot whose text is gone stays blank).
    @ViewBuilder private func lines(_ shape: BotRowShape) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            if shape.description > 0 {
                Text(description ?? " ")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .fadeTruncation()
                    .lineLimit(shape.description, reservesSpace: true)
            }
            if shape.activity > 0 {
                activity(lines: shape.activity)
            }
        }
    }

    @ViewBuilder private func activity(lines: Int) -> some View {
        if awaitingInput {
            Text("Waiting for your answer")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.ink)
                .fadeTruncation()
                .lineLimit(lines, reservesSpace: true)
                .accessibilityIdentifier("bot.awaitingInput")
        } else if isWorking {
            Text("Working…")
                .font(.footnote)
                .foregroundStyle(Theme.working)
                .fadeTruncation()
                .lineLimit(lines, reservesSpace: true)
                .accessibilityIdentifier("bot.working")
        } else if let preview {
            Text(preview)
                .font(.footnote)
                .foregroundStyle(Theme.ink2)
                .fadeTruncation()
                .lineLimit(lines, reservesSpace: true)
                .accessibilityIdentifier("bot.preview")
        } else if description == nil, let model {
            Text(model)
                .font(.footnote)
                .foregroundStyle(Theme.ink2)
                .fadeTruncation()
                .lineLimit(lines, reservesSpace: true)
        } else {
            Text(" ")
                .font(.footnote)
                .lineLimit(lines, reservesSpace: true)
        }
    }

    @ViewBuilder private var timeText: some View {
        if let lastActive = bot.lastActive {
            Text(formatter.string(for: lastActive, now: now))
                .font(Font.meta(.caption))
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var pin: some View {
        if bot.meta?.pinned == true {
            Image(systemName: "pin.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.ink3)
                .rotationEffect(.degrees(35))
                .accessibilityLabel("Pinned")
        }
    }

    private func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }
}

/// One pinned agent in the grid at the top of the Bots tab: a 64 pt avatar with its status badge and the name under it.
/// Fixed sizes (the name is 13 pt at every text size), so the grid has its final height on the first frame.
struct BotCell: View {
    static let avatarSize: CGFloat = 64
    /// Name line: 13 pt medium, one line (no Dynamic Type, so the cell never grows).
    static let nameFont = Font.system(.footnote, weight: .medium)

    var bot: BotProfile
    var avatar: UIImage?
    var awaitingInput = false
    var isWorking = false
    var placeholder = false

    private var status: RowStatus? { awaitingInput ? .needsInput : (isWorking ? .working : nil) }

    var body: some View {
        let look = AvatarLook(bot)
        VStack(spacing: Theme.Spacing.xs) {
            AvatarView(
                badge: placeholder ? .placeholderAvatar : AgentBadge(
                    name: bot.title, image: avatar, color: look.color, shape: look.shape, emoji: look.emoji, seed: look.seed,
                    hasPhoto: look.hasPhoto, isHermes: look.isHermes
                ),
                size: Self.avatarSize
            )
            .frame(width: Self.avatarSize, height: Self.avatarSize)
            .overlay(alignment: .bottomTrailing) {
                if let status {
                    ZStack {
                        Circle().fill(Color(.systemBackground)).frame(width: 19, height: 19)
                        StatusDot(color: status.color, pulsing: status.pulsing, size: 14).frame(width: 14, height: 14)
                    }
                    .offset(x: 2, y: 2)
                }
            }
            Text(bot.title)
                .font(Self.nameFont)
                .foregroundStyle(Theme.ink)
                .fadeTruncation()
                .lineLimit(1)
                .frame(minHeight: 18)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(bot.title + (awaitingInput ? ", waiting for your answer" : (isWorking ? ", working" : "")))
        .accessibilityAddTraits(.isButton)
    }
}
