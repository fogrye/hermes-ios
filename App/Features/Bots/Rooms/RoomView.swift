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
        .hidesBarWhileTyping(composerFocused)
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

    /// The transcript is the chat's collection view (`RoomTranscriptView`), under the composer's safe-area bar.
    private var transcript: some View {
        RoomTranscriptView(model: model)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                BottomAnchoredLayout {
                    RoomComposer(model: model, focused: $composerFocused)
                        .frame(maxWidth: Theme.Layout.columnWidth)
                        .frame(maxWidth: .infinity)
                }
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
