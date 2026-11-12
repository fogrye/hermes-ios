import HermesCore
import SwiftUI

/// Text with the `@mentions` drawn as accent text (identities, not pills).
func mentionHighlighted(_ text: String) -> AttributedString {
    var attributed = AttributedString(text)
    for range in RoomMentions.ranges(in: text) {
        guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
              let upper = AttributedString.Index(range.upperBound, within: attributed)
        else { continue }
        attributed[lower..<upper].foregroundColor = .accentColor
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

    var body: some View {
        VStack(alignment: .trailing, spacing: Theme.Spacing.xs) {
            ForEach(files) { file in
                Label(file.name, systemImage: file.isImage ? "photo" : "doc.fill")
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, Theme.Spacing.s)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
                    .opacity(phase == nil ? 1 : 0.65)
                    .accessibilityIdentifier("room.message.file")
            }
            if !text.isEmpty {
                Text(mentionHighlighted(text))
                    .padding(.horizontal, Theme.Spacing.m + 2)
                    .padding(.vertical, Theme.Spacing.s + 2)
                    .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
                    .opacity(phase == nil ? 1 : 0.65)
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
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
            Text("Sending…").font(.caption2).foregroundStyle(.secondary)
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

    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 32

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s + 2) {
            if let member {
                MemberAvatar(member: member, resolver: resolver, size: avatarSize)
            } else {
                AvatarView(name: title, image: nil, color: nil, size: avatarSize).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if let date {
                        Text(date, format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(.secondary)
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
            .foregroundStyle(isProblem ? Color.red : Color.secondary)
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
            Text("\(title) \(activity)").font(.footnote).foregroundStyle(.secondary)
            if case let .working(_, since?) = status.kind {
                Text(since, style: .timer).font(.footnote.monospacedDigit()).foregroundStyle(.tertiary)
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
            Label("\(title) needs your approval", systemImage: "exclamationmark.shield.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            if let description = action.approval?.description, !description.isEmpty {
                Text(description).font(.subheadline)
            }
            if let command = action.approval?.command, !command.isEmpty {
                Text(command)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(Theme.Spacing.m - 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            }
            if !action.allowsApprovingOnce {
                Text("This request shows nothing that could be reviewed, so it can only be denied.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: Theme.Spacing.s) {
                if action.allowsApprovingOnce {
                    button(.once, title: "Allow once")
                }
                if action.allowsDenying {
                    button(.deny, title: "Deny")
                }
            }
            .disabled(isAnswering)
            .opacity(isAnswering ? 0.6 : 1)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("room.approval")
    }

    private func button(_ choice: RoomApprovalChoice, title: String) -> some View {
        Button { onAnswer(choice) } label: { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: Theme.Radius.small + 2))
            .controlSize(.large)
            .tint(choice == .deny ? .red : .accentColor)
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
                .buttonStyle(.bordered)
                .disabled(isAnswering)
                .accessibilityIdentifier("room.retry")
        }
        .padding(Theme.Spacing.m)
        .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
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
                .foregroundStyle(.secondary)
            Button(action: onContinue) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .onAccentLabel()
            .controlSize(.large)
            .disabled(isContinuing)
            .accessibilityIdentifier("room.continue")
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("room.paused")
    }
}
