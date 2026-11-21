import HermesCore
import SwiftUI

/// Text with the `@mentions` drawn as accent text (identities, not pills).
func mentionHighlighted(_ text: String) -> AttributedString {
    var attributed = AttributedString(text)
    for range in RoomMentions.ranges(in: text) {
        guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
              let upper = AttributedString.Index(range.upperBound, within: attributed)
        else { continue }
        attributed[lower..<upper].foregroundColor = Theme.signalInk
        attributed[lower..<upper].font = .body.weight(.semibold)
    }
    return attributed
}

/// A file of one of the user's messages, as its bubble lists it (the name, and whether it is a picture).
struct RoomBubbleFile: Identifiable, Equatable {
    var id: String
    var name: String
    var isImage: Bool

    init(_ attachment: RoomAttachment) {
        id = attachment.attachmentID
        name = attachment.name
        isImage = attachment.kind == .image
    }

    init(_ attachment: PendingAttachment) {
        id = attachment.id.uuidString
        name = attachment.filename
        isImage = attachment.kind == .image
    }
}

/// The user's message: a right-aligned bubble (with the names of its files above it), with a footer while it is not
/// confirmed.
struct RoomUserBubble: View {
    var text: String
    var files: [RoomBubbleFile] = []
    var phase: PendingRoomMessage.Phase?
    var onRetry: () -> Void = {}
    var onDiscard: () -> Void = {}
    var onReplyInThread: (() -> Void)?

    private static let bubbleShape = UnevenRoundedRectangle(
        topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous
    )

    var body: some View {
        VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
            ForEach(files) { file in
                Label(file.name, systemImage: file.isImage ? "photo" : "doc.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fadeMiddleTruncation()
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, Theme.Spacing.s)
                    .background(Theme.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
                    .opacity(phase == nil ? 1 : 0.65)
                    .accessibilityIdentifier("room.message.file")
            }
            if !text.isEmpty {
                Text(mentionHighlighted(text))
                    .padding(.horizontal, Theme.Spacing.m + 2)
                    .padding(.vertical, Theme.Spacing.s + 2)
                    .background(Theme.userBubble, in: Self.bubbleShape)
                    .opacity(phase == nil ? 1 : 0.65)
                    .contentShape(.contextMenuPreview, Self.bubbleShape)
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                        switch phase {
                        case .uncertain, .failed:
                            Button("Send Again", systemImage: "arrow.clockwise", action: onRetry)
                            Button("Discard", systemImage: "trash", role: .destructive, action: onDiscard)
                        case .sending, nil:
                            EmptyView()
                        }
                        if let onReplyInThread {
                            Button("Reply in Thread", systemImage: "arrowshape.turn.up.left", action: onReplyInThread)
                        }
                    }
            }
            footer
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, Theme.Spacing.xxl)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("room.message.user")
    }

    private var accessibilityLabel: String {
        var label = "You: \(text)"
        if !files.isEmpty { label += (text.isEmpty ? "" : ". ") + "Files: " + files.map(\.name).joined(separator: ", ") }
        switch phase {
        case nil: break
        case .sending: label += ". Sending."
        case .uncertain: label += ". Not confirmed."
        case let .failed(reason): label += ". Not sent. \(reason)"
        }
        return label
    }

    @ViewBuilder
    private var footer: some View {
        switch phase {
        case nil:
            EmptyView()
        case .sending:
            Text("Sending…").font(Font.meta(.caption2)).foregroundStyle(Theme.ink3)
        case .uncertain:
            failureFooter("Not confirmed. It may have been sent.")
        case let .failed(reason):
            failureFooter(reason)
        }
    }

    private func failureFooter(_ text: String) -> some View {
        VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
            HStack(spacing: Theme.Spacing.m) {
                Button("Discard", action: onDiscard).accessibilityIdentifier("room.pending.discard")
                Button("Send Again", action: onRetry).accessibilityIdentifier("room.pending.retry")
            }
            .font(.caption.weight(.semibold))
        }
    }
}

/// A member's reply: its face and name above the Markdown body.
struct RoomMemberBubble: View {
    var member: RoomMember?
    var memberID: String
    var title: String
    var resolver: RoomMemberResolver
    var text: String
    var date: Date?
    var onReplyTo: (() -> Void)?
    var onReplyInThread: (() -> Void)?

    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 28

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s + 2) {
            if let member {
                MemberAvatar(member: member, resolver: resolver, size: avatarSize)
            } else {
                AvatarView(name: title, image: nil, color: nil, size: avatarSize).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(title).font(.system(.footnote, weight: .semibold)).foregroundStyle(Theme.ink)
                    if let date {
                        Text(date, format: .dateTime.hour().minute()).font(Font.meta(.caption2)).foregroundStyle(Theme.ink3)
                    }
                }
                MarkdownText(text: text)
            }
            Spacer(minLength: Theme.Spacing.l)
        }
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
            if let onReplyTo, let member {
                Button("Reply to @\(member.handle)", systemImage: "at", action: onReplyTo)
            }
            if let onReplyInThread {
                Button("Reply in Thread", systemImage: "arrowshape.turn.up.left", action: onReplyInThread)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(text)")
        .accessibilityIdentifier("room.message.member")
    }
}

/// A system row between the messages.
struct RoomNoticeRow: View {
    var text: String
    var isProblem: Bool

    var body: some View {
        Label(text, systemImage: isProblem ? "exclamationmark.triangle.fill" : "info.circle")
            .font(.footnote)
            .foregroundStyle(isProblem ? Color.red : Theme.ink2)
            .labelStyle(.titleAndIcon)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.xs)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("room.notice")
    }
}

/// "Scout is using terminal" under the last message while a member works.
struct RoomTypingRow: View {
    var status: RoomMemberStatus
    var title: String
    var activity: String
    var resolver: RoomMemberResolver

    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 24

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            MemberAvatar(member: status.member, resolver: resolver, size: avatarSize)
            Text("\(title) \(activity)").font(.footnote).foregroundStyle(Theme.working)
            if case let .working(_, since?) = status.kind {
                Text(since, style: .timer).font(Font.meta(.footnote)).foregroundStyle(Theme.ink3)
            }
            ProgressView().controlSize(.mini).tint(Theme.working)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(activity)")
        .accessibilityIdentifier("room.typing")
    }
}

/// A member's command that waits for the user's answer.
struct RoomApprovalCard: View {
    var title: String
    var action: RoomPendingAction
    var isAnswering: Bool
    var onAnswer: (RoomApprovalChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Label {
                Text("\(title) needs your approval")
            } icon: {
                Circle().fill(Theme.needsInput).frame(width: 10, height: 10)
            }
                .font(.headline)
                .foregroundStyle(Theme.ink)
            if let description = action.approval?.description, !description.isEmpty {
                Text(description).font(.subheadline)
            }
            if let command = action.approval?.command, !command.isEmpty {
                Text(command)
                    .font(Font.meta(.footnote))
                    .textSelection(.enabled)
                    .padding(Theme.Spacing.m - 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            }
            if !action.allowsApprovingOnce {
                Text("This request shows nothing that could be reviewed, so it can only be denied.")
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
            }
            HStack(spacing: Theme.Spacing.s) {
                if action.allowsDenying {
                    button(.deny, title: "Deny")
                }
                if action.allowsApprovingOnce {
                    button(.once, title: "Allow Once")
                }
            }
            .disabled(isAnswering)
            .opacity(isAnswering ? 0.6 : 1)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).strokeBorder(Theme.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("room.approval")
    }

    private func button(_ choice: RoomApprovalChoice, title: String) -> some View {
        Button { onAnswer(choice) } label: { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(RoomChoiceStyle(primary: choice == .once))
            .accessibilityIdentifier("room.approval.\(choice == .once ? "allow" : "deny")")
    }
}

/// A stalled attempt the driver offers to retry.
struct RoomRetryCard: View {
    var title: String
    var isAnswering: Bool
    var onRetry: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Label("\(title) is stuck", systemImage: "arrow.triangle.2.circlepath")
                .font(.subheadline)
            Spacer(minLength: 0)
            Button("Retry", action: onRetry)
                .buttonStyle(RoomChoiceStyle(primary: false))
                .disabled(isAnswering)
                .accessibilityIdentifier("room.retry")
        }
        .padding(Theme.Spacing.m)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// A discussion paused at its cap: Continue gives it one more budget.
struct RoomPausedCard: View {
    var text: String
    var isContinuing: Bool
    var onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label(text, systemImage: "pause.circle.fill").font(.subheadline.weight(.medium))
            Text("Continue lets the members go on for one more round of messages.")
                .font(.footnote)
                .foregroundStyle(Theme.ink2)
            Button(action: onContinue) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(RoomChoiceStyle(primary: true))
            .disabled(isContinuing)
            .accessibilityIdentifier("room.continue")
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).strokeBorder(Theme.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("room.paused")
    }
}

/// The chat approval card's answer button: the primary one amber with a dark label, the rest quiet fills (44pt capsules).
private struct RoomChoiceStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, Theme.Spacing.l)
            .frame(minHeight: 44)
            .background(primary ? Theme.signal : Theme.fill, in: Capsule())
            .modifier(RoomLabelColor(primary: primary))
            .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.4))
            .contentShape(Capsule())
    }
}

private struct RoomLabelColor: ViewModifier {
    let primary: Bool
    func body(content: Content) -> some View {
        if primary { content.onAccentLabel() } else { content.foregroundStyle(Theme.ink) }
    }
}
