import HermesCore
import SwiftUI

/// A group chat: one transcript with the speaker's name and face, what the members do right now, and a composer that
/// understands `@member`.
struct RoomView: View {
    @Bindable var model: RoomViewModel

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var showsDetails = false
    @FocusState private var composerFocused: Bool

    /// The system draws the top effect per OS (soft on iOS 26, frosted on iOS 27). iOS 27 draws no bottom effect for the
    /// safe-area-bar composer under `.automatic`, so it keeps the soft fade there.
    private static var bottomEdgeStyle: ScrollEdgeEffectStyle {
        if #available(iOS 27, *) { .soft } else { .automatic }
    }

    var body: some View {
        Group {
            if model.isGone {
                ContentUnavailableView {
                    Label("Group chat disbanded", systemImage: "person.3")
                } description: {
                    Text("This group chat no longer exists.")
                } actions: {
                    Button("Back") { dismiss() }.accessibilityIdentifier("room.gone.back")
                }
                .accessibilityIdentifier("room.gone")
            } else {
                transcript
            }
        }
        .navigationTitle(model.title)
        .navigationSubtitle(model.statusLine)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Details", systemImage: "info.circle") { showsDetails = true }
                    .disabled(model.isGone)
                    .accessibilityIdentifier("room.details")
            }
        }
        .sheet(isPresented: $showsDetails) { RoomDetailsView(model: model) }
        .toast($model.toast)
        .onAppear { if scenePhase == .active { model.start() } }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.start() } else { model.stop() }
        }
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if model.loadState == .loading && model.rows.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, Theme.Spacing.xxl)
                } else if case let .failed(message) = model.loadState, model.rows.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't open the group chat", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    }
                } else if model.rows.isEmpty {
                    welcome
                }
                ForEach(model.rows) { row in
                    rowView(row)
                }
                tail
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("room.transcript")
        .scrollEdgeEffectStyle(.automatic, for: .top)
        .scrollEdgeEffectStyle(Self.bottomEdgeStyle, for: .bottom)
        .safeAreaBar(edge: .bottom, spacing: 0) { RoomComposer(model: model, focused: $composerFocused) }
    }

    /// An empty room opens on its members.
    private var welcome: some View {
        VStack(spacing: Theme.Spacing.m) {
            HStack(spacing: -Theme.Spacing.s) {
                ForEach(model.members) { member in
                    MemberAvatar(member: member, resolver: model.resolver, size: 44)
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

    @ViewBuilder
    private func rowView(_ row: RoomRow) -> some View {
        switch row {
        case let .user(message):
            RoomUserBubble(
                text: message.text, files: message.attachments.map(RoomBubbleFile.init),
                onReplyInThread: message.threadID.map { id in { model.replyInThread(id, excerpt: message.text) } }
            )
        case let .pending(message):
            RoomUserBubble(
                text: message.text, files: message.files.map(RoomBubbleFile.init), phase: message.phase,
                onRetry: { Task { await model.resend(message.id) } },
                onDiscard: { model.discard(message.id) }
            )
        case let .member(message):
            let member = model.member(id: message.memberID)
            RoomMemberBubble(
                member: member, memberID: message.memberID, title: member.map(model.title(for:)) ?? message.memberID,
                resolver: model.resolver, text: message.text, date: message.date,
                onReplyTo: member.map { member in { model.replyTo(member) } },
                onReplyInThread: message.threadID.map { id in { model.replyInThread(id, excerpt: message.text) } }
            )
        case let .notice(notice):
            RoomNoticeRow(text: model.text(for: notice), isProblem: model.isProblem(notice))
        }
    }

    /// What the room waits on, after the last message.
    @ViewBuilder
    private var tail: some View {
        ForEach(model.approvals) { action in
            RoomApprovalCard(
                title: model.member(id: action.memberID).map(model.title(for:)) ?? "A member",
                action: action, isAnswering: model.answering.contains(action.id)
            ) { choice in
                Task { await model.answer(action, choice: choice) }
            }
        }
        ForEach(model.retries) { action in
            RoomRetryCard(
                title: model.member(id: action.memberID).map(model.title(for:)) ?? "A member",
                isAnswering: model.answering.contains(action.id)
            ) {
                Task { await model.retry(action) }
            }
        }
        if let pause = model.pause {
            RoomPausedCard(
                text: model.text(for: RoomNotice(
                    eventID: pause.discussionEventID, seq: 0, kind: .paused(reasonCode: pause.reasonCode), date: nil
                )),
                isContinuing: model.isContinuing
            ) {
                Task { await model.continueDiscussion() }
            }
        }
        ForEach(model.workingMembers) { status in
            RoomTypingRow(
                status: status, title: model.title(for: status.member), activity: model.activity(of: status), resolver: model.resolver
            )
        }
    }

}

/// The composer apart from the transcript: typing invalidates only this view, never the list.
private struct RoomComposer: View {
    @Bindable var model: RoomViewModel
    var focused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let asking = model.askingMember {
                Button {
                    model.replyTo(asking)
                    focused.wrappedValue = true
                } label: {
                    Label("\(model.title(for: asking)) is waiting for your answer", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(.yellow)
                .accessibilityIdentifier("room.needsYou")
            }
            if !model.mentionSuggestions.isEmpty {
                suggestions
            }
            if let target = model.replyTarget {
                HStack(spacing: Theme.Spacing.s) {
                    Label("Replying in thread: \(target.excerpt)", systemImage: "arrowshape.turn.up.left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fadeTruncation()
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Cancel Thread Reply", systemImage: "xmark.circle.fill") { model.cancelThreadReply() }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("room.replyChip")
            }
            if !model.attachments.isEmpty || model.loadingAttachmentCount > 0 {
                AttachmentStrip(
                    attachments: model.attachments, loadingCount: model.loadingAttachmentCount,
                    onRemove: { model.removeAttachment(id: $0) }
                )
            }
            if let problem = model.attachmentError {
                HStack(spacing: Theme.Spacing.s) {
                    Label(problem, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Spacer(minLength: 0)
                    Button("Dismiss", systemImage: "xmark.circle.fill") { model.attachmentError = nil }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("room.attachmentError")
            }
            HStack(alignment: .bottom, spacing: Theme.Spacing.s) {
                TextField("Message the group", text: $model.draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused(focused)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, Theme.Spacing.s)
                    .background(
                        Color(.secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
                    )
                    .accessibilityIdentifier("room.composer")
                if model.canStop {
                    Button("Stop", systemImage: "stop.circle.fill") { Task { await model.stopWork() } }
                        .labelStyle(.iconOnly)
                        .font(.title)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("room.stop")
                }
                Button("Send", systemImage: "arrow.up.circle.fill") { Task { await model.send() } }
                    .labelStyle(.iconOnly)
                    .font(.title)
                    .disabled(!model.canSend)
                    .accessibilityIdentifier("room.send")
            }
            if model.canSend {
                Text("To: \(model.audienceDescription)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("room.audience")
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        // No bar material: the safe-area bar's scroll edge effect is the backdrop.
    }

    private var suggestions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(model.mentionSuggestions) { member in
                    Button { model.insertMention(member) } label: {
                        HStack(spacing: Theme.Spacing.xs) {
                            MemberAvatar(member: member, resolver: model.resolver, size: 22)
                            Text("@\(member.handle)").font(.subheadline)
                        }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityLabel("Mention \(model.title(for: member))")
                    .accessibilityIdentifier("room.mention.\(member.handle)")
                }
            }
        }
        .accessibilityIdentifier("room.mentions")
    }
}
