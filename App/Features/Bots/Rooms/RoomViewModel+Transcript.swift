import HermesCore
import SwiftUI

/// What one cell of a group chat's transcript shows. Equal exactly when its view would draw the same, so the transcript
/// reconfigures only the cells whose cell changed (`TranscriptCellItem`).
nonisolated enum RoomCell: Equatable {
    case user(RoomUserMessage)
    case pending(PendingRoomMessage)
    case member(RoomMemberMessage, member: RoomMember?, title: String)
    case notice(text: String, isProblem: Bool)
    /// A member's command that waits for the user's answer.
    case approval(RoomPendingAction, title: String, isAnswering: Bool)
    /// A stalled attempt the driver offers to retry.
    case retry(RoomPendingAction, title: String, isAnswering: Bool)
    case paused(text: String, isContinuing: Bool)
    /// "Scout is using terminal", under the last message while a member works.
    case typing(RoomMemberStatus, title: String, activity: String)
    /// An empty room opens on its members.
    case welcome([RoomMember])
}

/// What the cells of a group chat can do. The closures hold the model weakly: the transcript keeps them for the life of the
/// screen.
struct RoomCellActions {
    var replyTo: (_ memberID: String) -> Void = { _ in }
    var replyInThread: (_ threadID: String, _ excerpt: String) -> Void = { _, _ in }
    var resend: (_ id: String) -> Void = { _ in }
    var discard: (_ id: String) -> Void = { _ in }
    var answer: (RoomPendingAction, RoomApprovalChoice) -> Void = { _, _ in }
    var retry: (RoomPendingAction) -> Void = { _ in }
    var continueDiscussion: () -> Void = {}
}

/// What a room's cells need besides their own data: the faces and the actions. The same for the life of the screen (the
/// resolver reads the Bots list through observation, the closures hold the model weakly), so two contexts are always equal
/// and an update never reconfigures every cell for it.
struct RoomCellContext: Equatable {
    var resolver: RoomMemberResolver
    var actions: RoomCellActions

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension [RoomRow] {
    /// The first reply of a member after the user's newest message (sent, or still on its way): the message a send lands at
    /// the top of the screen. The thinking and typing rows before it are followed, never landed; `nil` until a member has
    /// answered. With several members answering it stays the first one, wherever the others land.
    nonisolated var newestReplyStartID: String? {
        guard let message = lastIndex(where: {
            switch $0 {
            case .user, .pending: true
            case .member, .notice: false
            }
        }) else { return nil }
        for row in self[(message + 1)...] {
            if case .member = row { return row.id }
        }
        return nil
    }
}

extension RoomViewModel {
    /// The cells of the transcript, in order: the welcome of an empty room, every row of the log and the unconfirmed
    /// messages, then what the room waits on (approvals, retries, the pause, the members at work).
    func transcriptItems(context: RoomCellContext) -> [TranscriptCellItem] {
        var cells: [(id: String, cell: RoomCell)] = []
        if rows.isEmpty, loadState != .loading, !isFailed {
            cells.append(("room.welcome", .welcome(members)))
        }
        for row in rows {
            switch row {
            case let .user(message): cells.append((row.id, .user(message)))
            case let .pending(message): cells.append((row.id, .pending(message)))
            case let .member(message):
                let member = member(id: message.memberID)
                cells.append((row.id, .member(message, member: member, title: member.map(title(for:)) ?? message.memberID)))
            case let .notice(notice): cells.append((row.id, .notice(text: text(for: notice), isProblem: isProblem(notice))))
            }
        }
        for action in approvals {
            let cell = RoomCell.approval(action, title: title(ofMemberID: action.memberID), isAnswering: answering.contains(action.id))
            cells.append(("approval:" + action.id, cell))
        }
        for action in retries {
            let cell = RoomCell.retry(action, title: title(ofMemberID: action.memberID), isAnswering: answering.contains(action.id))
            cells.append(("retry:" + action.id, cell))
        }
        if let pause {
            let notice = RoomNotice(eventID: pause.discussionEventID, seq: 0, kind: .paused(reasonCode: pause.reasonCode), date: nil)
            cells.append(("room.paused", .paused(text: text(for: notice), isContinuing: isContinuing)))
        }
        for status in workingMembers {
            cells.append(("typing:" + status.id, .typing(status, title: title(for: status.member), activity: activity(of: status))))
        }
        return cells.enumerated().map { index, entry in
            TranscriptCellItem(id: entry.id, gap: index == 0 ? 0 : Theme.Spacing.l, content: .room(entry.cell, context))
        }
    }

    /// The first member message after the user's newest, as a transcript item id (`[RoomRow].newestReplyStartID`).
    var replyStartID: String? { rows.newestReplyStartID }

    private var isFailed: Bool {
        if case .failed = loadState { true } else { false }
    }

    private func title(ofMemberID id: String) -> String {
        member(id: id).map(title(for:)) ?? "A member"
    }
}

/// One cell of a group chat's transcript.
struct RoomCellView: View {
    let cell: RoomCell
    let context: RoomCellContext

    var body: some View {
        switch cell {
        case let .user(message):
            RoomUserBubble(
                text: message.text, files: message.attachments.map(RoomBubbleFile.init),
                onReplyInThread: message.threadID.map { id in { context.actions.replyInThread(id, message.text) } }
            )
        case let .pending(message):
            RoomUserBubble(
                text: message.text, files: message.files.map(RoomBubbleFile.init), phase: message.phase,
                onRetry: { context.actions.resend(message.id) },
                onDiscard: { context.actions.discard(message.id) }
            )
        case let .member(message, member, title):
            RoomMemberBubble(
                member: member, memberID: message.memberID, title: title, resolver: context.resolver, text: message.text,
                date: message.date,
                onReplyTo: member.map { member in { context.actions.replyTo(member.memberID) } },
                onReplyInThread: message.threadID.map { id in { context.actions.replyInThread(id, message.text) } }
            )
        case let .notice(text, isProblem):
            RoomNoticeRow(text: text, isProblem: isProblem)
        case let .approval(action, title, isAnswering):
            RoomApprovalCard(title: title, action: action, isAnswering: isAnswering) { choice in
                context.actions.answer(action, choice)
            }
        case let .retry(action, title, isAnswering):
            RoomRetryCard(title: title, isAnswering: isAnswering) { context.actions.retry(action) }
        case let .paused(text, isContinuing):
            RoomPausedCard(text: text, isContinuing: isContinuing) { context.actions.continueDiscussion() }
        case let .typing(status, title, activity):
            RoomTypingRow(status: status, title: title, activity: activity, resolver: context.resolver)
        case let .welcome(members):
            RoomWelcome(members: members, resolver: context.resolver)
        }
    }
}

/// An empty room opens on its members.
struct RoomWelcome: View {
    let members: [RoomMember]
    let resolver: RoomMemberResolver

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            HStack(spacing: -Theme.Spacing.s) {
                ForEach(members) { member in
                    MemberAvatar(member: member, resolver: resolver, size: 44)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                }
            }
            Text("Say something to the group").font(.headline)
            Text("Mention a bot with @ to ask only that bot. Without a mention, everyone may answer.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Spacing.xxl)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("room.welcome")
    }
}
