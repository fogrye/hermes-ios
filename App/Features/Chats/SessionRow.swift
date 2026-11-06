import HermesCore
import SwiftUI
import UIKit

/// The small avatar a chat of a non-default agent carries.
nonisolated struct AgentBadge: Equatable {
    var name: String
    var image: UIImage?
    var color: Color?
    var shape: AvatarShape = .circle
    var emoji: String?
    var seed = ""
}

extension BotsViewModel {
    /// The badge of a chat or job that belongs to an agent other than the default one (`nil` for the default agent).
    func badge(forProfile profile: String?) -> AgentBadge? {
        guard let name = ProfileScope.normalized(profile) else { return nil }
        guard let bot = bot(named: name) else { return AgentBadge(name: name, image: avatarImage(named: name), color: nil) }
        let look = AvatarLook(bot)
        return AgentBadge(
            name: bot.title, image: avatarImage(named: name), color: look.color, shape: look.shape, emoji: look.emoji, seed: look.seed
        )
    }
}

/// One row of the chat list: status gutter, title + preview, age.
struct SessionRow: View, Equatable {
    var session: SessionSummary
    var now: Date
    /// Set for chats of an agent other than the default one.
    var agent: AgentBadge?
    /// The chat waits for the user's answer to an approval or clarify request.
    var awaitingInput = false
    var formatter = RelativeTimeFormatter()

    /// Equal when what is drawn is equal: the session, its agent badge and its age text (`now` itself changes every tick).
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.agent == rhs.agent && lhs.age == rhs.age && lhs.awaitingInput == rhs.awaitingInput
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var dotSize = 8
    @ScaledMetric(relativeTo: .body) private var badgeSize = 18
    @ScaledMetric(relativeTo: .body) private var gutterWidth = 14
    @ScaledMetric(relativeTo: .body) private var gutterHeight = 22

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            gutter
            if dynamicTypeSize.isAccessibilitySize {
                // Large text: stack everything so titles wrap instead of truncating to a few letters.
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    titleLine(lineLimit: 3)
                    previewLine(lineLimit: 2)
                    ageLine
                }
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    titleLine(lineLimit: 1)
                    previewLine(lineLimit: 1)
                }
                Spacer(minLength: Theme.Spacing.s)
                ageLine
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private func titleLine(lineLimit: Int) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(session.displayTitle)
                .font(.body.weight(session.unread ? .semibold : .regular))
                .foregroundStyle(session.title == nil ? .secondary : .primary)
                .lineLimit(lineLimit)
            if let agent {
                AvatarView(badge: agent, size: badgeSize)
                    .accessibilityIdentifier("chat.row.agent")
            }
        }
    }

    private func previewLine(lineLimit: Int) -> some View {
        Text(previewText)
            .font(.subheadline)
            .foregroundStyle(awaitingInput ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .lineLimit(lineLimit)
    }

    @ViewBuilder private var ageLine: some View {
        if let age {
            Text(age)
                .font(.footnote)
                .foregroundStyle(session.unread ? .primary : .secondary)
                .monospacedDigit()
        }
    }

    /// Waiting for the user: yellow dot; running: pulsing blue; unread: grey dot; pinned: a pin; otherwise the gutter
    /// stays empty so titles align.
    private var gutter: some View {
        ZStack {
            if awaitingInput {
                StatusDot(color: Theme.needsInput, size: dotSize)
            } else if session.isActive {
                StatusDot(color: Theme.working, pulsing: true, size: dotSize)
            } else if session.unread {
                StatusDot(color: Theme.unread, size: dotSize)
            } else if session.pinned {
                Image(systemName: "pin.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(35))
            }
        }
        .frame(width: gutterWidth, height: gutterHeight)
    }

    private var previewText: String {
        if awaitingInput { return "Waiting for your answer" }
        let text = (session.preview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? " " : text
    }

    nonisolated private var age: String? {
        DateGrouping.activityDate(session).map { formatter.string(for: $0, now: now) }
    }

    private var accessibilityText: String {
        var parts = [session.displayTitle]
        if awaitingInput { parts.append("Needs your input") }
        if session.isActive { parts.append("Running") }
        if session.unread { parts.append("Unread") }
        if session.pinned { parts.append("Pinned") }
        if awaitingInput {
            parts.append("Waiting for your answer")
        } else if let preview = session.preview, !preview.isEmpty {
            parts.append(preview)
        }
        if let agent { parts.append("Agent \(agent.name)") }
        if let age { parts.append(age) }
        return parts.joined(separator: ", ")
    }
}

#Preview {
    List {
        SessionRow(
            session: SessionSummary(id: "1", title: "List two fruits", preview: "Apple and banana.", unread: true, isActive: true,
                                    lastActive: Date().addingTimeInterval(-300)),
            now: .now
        )
        SessionRow(
            session: SessionSummary(id: "2", title: nil, preview: "", profile: "research", isDefaultProfile: false,
                                    lastActive: Date().addingTimeInterval(-90_000)),
            now: .now,
            agent: AgentBadge(name: "Research", image: nil, color: .teal)
        )
    }
}
