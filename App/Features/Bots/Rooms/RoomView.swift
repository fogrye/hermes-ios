import HermesCore
import HermesMedia
import PhotosUI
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
        .background(Theme.ground)
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .fitsTitleView()
        .hidesBarWhileTyping(composerFocused)
        .toolbar {
            ToolbarItem(placement: .principal) {
                let details = $showsDetails
                RoomHeader(model: model, openDetails: { details.wrappedValue = true })
            }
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
            .keepsKeyboardRoomInBackSwipe()
    }
}

/// The composer apart from the transcript: typing invalidates only this view, never the list.
private struct RoomComposer: View {
    @Bindable var model: RoomViewModel
    var focused: FocusState<Bool>.Binding
    @State private var photoItems: [PhotosPickerItem] = []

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
                .tint(Theme.needsInput)
                .accessibilityIdentifier("room.needsYou")
            }
            if !model.mentionSuggestions.isEmpty {
                suggestions
            }
            if let target = model.replyTarget {
                HStack(spacing: Theme.Spacing.s) {
                    Label("Replying in thread: \(target.excerpt)", systemImage: "arrowshape.turn.up.left")
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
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
                PhotosPicker(selection: $photoItems, maxSelectionCount: 4, matching: .images) {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 34, height: 34)
                        .background(Theme.fill, in: Circle())
                }
                .accessibilityLabel("Attach")
                .accessibilityIdentifier("room.attach")
                TextField("Message the group", text: $model.draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused(focused)
                    .padding(.vertical, Theme.Spacing.s)
                    .accessibilityIdentifier("room.composer")
                if model.canStop {
                    Button("Stop", systemImage: "stop.fill") { Task { await model.stopWork() } }
                        .buttonStyle(RoomRoundButtonStyle(fill: Theme.ink, label: Theme.ground))
                        .accessibilityIdentifier("room.stop")
                }
                Button("Send", systemImage: "arrow.up") { Task { await model.send() } }
                    .buttonStyle(RoomRoundButtonStyle(fill: Theme.signal, label: Color.black.opacity(0.88)))
                    .disabled(!model.canSend)
                    .accessibilityIdentifier("room.send")
            }
            .padding(Theme.Spacing.s)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                model.attach(inOrder: items.map { item in
                    { @concurrent @Sendable in try await AttachmentLoader.load(item) }
                })
            }
            if model.canSend {
                Text("To: \(model.audienceDescription)")
                    .font(Font.meta(.caption))
                    .foregroundStyle(Theme.ink3)
                    .accessibilityIdentifier("room.audience")
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        // No bar material: the safe-area bar's scroll edge effect is the backdrop.
    }

    private var suggestions: some View {
        // Hugs its chips (as the board shows); a long list scrolls inside the same glass.
        ViewThatFits(in: .horizontal) {
            chips.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            ScrollView(.horizontal, showsIndicators: false) { chips }
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("room.mentions")
    }

    private var chips: some View {
        HStack(spacing: Theme.Spacing.xs) {
            ForEach(Array(model.mentionSuggestions.enumerated()), id: \.element.id) { index, member in
                Button { model.insertMention(member) } label: {
                    HStack(spacing: Theme.Spacing.xs + 2) {
                        MemberAvatar(member: member, resolver: model.resolver, size: 20)
                        Text(model.title(for: member)).font(.system(.footnote, weight: .medium))
                    }
                    .padding(.leading, Theme.Spacing.xs + 2)
                    .padding(.trailing, Theme.Spacing.m)
                    .padding(.vertical, Theme.Spacing.xs + 1)
                    .background(index == 0 ? Color.primary.opacity(0.07) : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink)
                .accessibilityLabel("Mention \(model.title(for: member))")
                .accessibilityIdentifier("room.mention.\(member.handle)")
            }
        }
        .padding(Theme.Spacing.xs)
    }
}

/// The composer's round button: Send is the amber signal with a dark arrow, Stop is ink.
private struct RoomRoundButtonStyle: ButtonStyle {
    let fill: Color
    let label: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(label)
            .frame(width: 38, height: 38)
            .background(fill, in: Circle())
            .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1 : 0.4))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Circle())
    }
}

/// The group chat's title: the members' faces (three at most, then "+N") before the name and, while it matters, the room's
/// state under both (the same header as every chat). A tap on either opens the room's details.
private struct RoomHeader: View {
    let model: RoomViewModel
    let openDetails: () -> Void

    @Environment(\.connectionStatus) private var connectionStatus

    var body: some View {
        let members = model.members
        let resolver = model.resolver
        ChatHeaderView(
            title: model.title, state: model.headerState(connection: connectionStatus?.display),
            titleAction: openDetails, titleHint: "Shows the group chat's details",
            leadLabel: "Members", leadHint: "Shows the group chat's details", leadIdentifier: "room.members",
            leadIsSpoken: false, leadAction: openDetails, titleIdentifier: "room.title",
            lead: { size in
                HStack(spacing: -5) {
                    ForEach(Array(members.prefix(3))) { member in
                        MemberAvatar(member: member, resolver: resolver, size: size - 4)
                            .padding(2)
                            .background(Theme.ground, in: Circle())
                    }
                    if members.count > 3 {
                        Text("+\(members.count - 3)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, Theme.Spacing.s)
                            .frame(height: size - 4)
                            .background(Theme.hairline, in: Capsule())
                            .padding(2)
                            .background(Theme.ground, in: Capsule())
                    }
                }
            }
        )
    }
}
