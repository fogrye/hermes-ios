import HermesShare
import SwiftUI

/// The sheet: where it goes, what is shared, an optional message, and the two ways to hand it over.
struct ShareSheetView: View {
    @Bindable var model: ShareModel
    @State private var path: [ShareRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch model.access {
                case .ready:
                    if model.savedWithoutOpening {
                        SavedNotice(model: model)
                    } else {
                        ShareForm(model: model)
                    }
                case .signedOut:
                    BlockedNotice(
                        model: model, symbol: "person.crop.circle.badge.exclamationmark", title: "Sign in to Hermes",
                        detail: "Open Hermes and sign in to your gateway, then share again."
                    )
                case .notSetUp:
                    BlockedNotice(
                        model: model, symbol: "arrow.up.forward.app", title: "Open Hermes first",
                        detail: "Open Hermes once and sign in. After that you can share to it from any app."
                    )
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Hermes").font(.system(.body, weight: .semibold))
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: model.cancel)
                        .disabled(model.isSending)
                }
                if model.access == .ready, !model.savedWithoutOpening {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            Task { await model.hand(autoSend: true) }
                        } label: {
                            ZStack {
                                Text("Send").opacity(model.isSending ? 0 : 1)
                                if model.isSending { ProgressView() }
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .tint(SharePalette.signal)
                        .foregroundStyle(Color(red: 0.1, green: 0.075, blue: 0))
                        .disabled(!model.canSend)
                        .accessibilityIdentifier("share.send")
                    }
                }
            }
            .navigationDestination(for: ShareRoute.self) { _ in
                DestinationPicker(model: model) { path.removeAll() }
            }
            .background(SharePalette.ground)
        }
        .tint(SharePalette.ink)
    }
}

enum ShareRoute: Hashable {
    case destination
}

/// Nobody to send to: signed out, or the app never ran.
private struct BlockedNotice: View {
    let model: ShareModel
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        } actions: {
            Button("Open Hermes") { Task { await model.openApp() } }
                .buttonStyle(SignalButtonStyle())
                .frame(maxWidth: 240)
        }
    }
}

/// The share is in the App Group but the app could not be opened from here: it picks the share up when it is opened.
private struct SavedNotice: View {
    let model: ShareModel

    var body: some View {
        ContentUnavailableView {
            Label("Saved for Hermes", systemImage: "checkmark.circle")
        } description: {
            Text("Open Hermes to continue. It is waiting there.")
        } actions: {
            Button("Done", action: model.finish)
                .buttonStyle(SignalButtonStyle())
                .frame(maxWidth: 240)
        }
    }
}

/// What is shared, the message, and where it goes: the agents and group chats (a new chat or the agent's Bot Chat), the
/// recent chats, and the quiet way to open the app instead.
private struct ShareForm: View {
    @Bindable var model: ShareModel
    @FocusState private var messageFocused: Bool

    private var recents: [ShareContext.Chat] { Array(model.context.chats.prefix(3)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.linkCount + model.textCount > 0 {
                    VStack(spacing: 8) {
                        ForEach(0..<model.linkCount, id: \.self) { index in
                            LinkRow(link: model.link(at: index), isLoading: model.isReading)
                        }
                        ForEach(0..<model.textCount, id: \.self) { index in
                            TextRow(text: model.text(at: index), isLoading: model.isReading)
                        }
                    }
                }
                if !model.attachmentSlots.isEmpty {
                    AttachmentChips(model: model)
                }
                TextField("Add a message (optional)", text: $model.message, axis: .vertical)
                    .lineLimit(2...6)
                    .focused($messageFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(SharePalette.surface, in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(SharePalette.hairline, lineWidth: 1) }
                    .accessibilityIdentifier("share.message")
                if showsChosenDestination { chosen }
                destinations
                chats
                Button("Open in Hermes instead") { Task { await model.hand(autoSend: false) } }
                    .font(.system(.subheadline, weight: .medium))
                    .foregroundStyle(SharePalette.signalInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .disabled(!model.canSend)
                    .accessibilityIdentifier("share.open")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(SharePalette.ground)
        .disabled(model.isSending)
    }

    /// An older chat picked under "More" is not among the three recents below, so the form would show no choice at all: it
    /// says where the share goes. Agents, Bot Chats and group chats always show in the row of destinations.
    private var showsChosenDestination: Bool {
        guard case let .chat(chat) = model.destination else { return false }
        return !recents.contains { $0.id == chat.id }
    }

    private var chosen: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Sending to").padding(.horizontal, 4)
            NavigationLink(value: ShareRoute.destination) {
                HStack {
                    DestinationLabel(choice: model.destination, container: model.container, showsNewChatTitle: false)
                        .foregroundStyle(SharePalette.ink)
                    Spacer(minLength: 8)
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(SharePalette.ink)
                }
                .padding(.horizontal, 14)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .background(SharePalette.surface, in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(SharePalette.hairline, lineWidth: 1) }
            .accessibilityIdentifier("share.chosen")
        }
    }

    /// Where it goes: the agents and the group chats as faces in one row, and under it what kind of chat with the picked
    /// agent (a new one, or its Bot Chat). The row and the control keep their height whatever is picked.
    private var destinations: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("Send to").padding(.horizontal, 4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.context.agents) { agent in
                            DestinationTile(title: agent.title, isOn: model.destination.agent?.id == agent.id) {
                                model.chooseAgent(agent)
                            } face: {
                                AgentAvatar(file: agent.avatarFile, name: agent.title, container: model.container, size: 44)
                            }
                            .id(Self.tileID(for: .newChat(agent)))
                            .accessibilityIdentifier("share.agent.\(agent.id)")
                        }
                        ForEach(model.context.groupChats) { room in
                            DestinationTile(title: room.name, isOn: model.destination == .room(room)) {
                                model.choose(.room(room))
                            } face: {
                                GroupAvatar(members: room.members, container: model.container, side: 44)
                            }
                            .id(Self.tileID(for: .room(room)))
                            .accessibilityIdentifier("share.room.\(room.roomID)")
                        }
                    }
                }
                .onAppear { proxy.scrollTo(Self.tileID(for: model.destination), anchor: .center) }
            }
            modeRow
        }
    }

    private static func tileID(for choice: DestinationChoice) -> String {
        switch choice {
        case let .newChat(agent), let .botChat(agent): "agent.\(agent.id)"
        case let .room(room): "room.\(room.roomID)"
        case .chat: "chat"
        }
    }

    /// New chat | Bot Chat for the picked agent. Under a group chat it says what the group is instead; under an older chat
    /// neither segment is selected.
    private var modeRow: some View {
        Group {
            if case let .room(room) = model.destination {
                Text(room.subtitle)
                    .font(.system(.subheadline, weight: .medium))
                    .foregroundStyle(SharePalette.ink2)
                    .frame(maxWidth: .infinity)
            } else {
                Picker("Kind of chat", selection: Binding(
                    get: { model.destination.agentMode },
                    set: { if let mode = $0 { model.chooseMode(mode) } }
                )) {
                    ForEach(AgentMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("share.mode")
            }
        }
        .frame(height: 36)
    }

    private var chats: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionTitle("Recent chats")
                Spacer()
                NavigationLink(value: ShareRoute.destination) {
                    Text("More").font(.system(.footnote, weight: .medium)).foregroundStyle(SharePalette.signalInk)
                }
                .accessibilityIdentifier("share.destination")
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(recents.enumerated()), id: \.element.id) { index, chat in
                    let choice = DestinationChoice.chat(chat)
                    let isOn = model.destination == choice
                    Button { model.choose(choice) } label: {
                        HStack(spacing: 12) {
                            AgentAvatar(file: chat.avatarFile, name: chat.agentTitle ?? chat.title, container: model.container, size: 28)
                            Text(chat.title)
                                .font(.system(.subheadline, weight: .medium))
                                .foregroundStyle(SharePalette.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            if isOn {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(SharePalette.ink)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 52)
                        .background(isOn ? SharePalette.ink.opacity(0.04) : Color.clear)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityIdentifier(choice.rowIdentifier)
                    if index < recents.count - 1 { SharePalette.hairline.frame(height: 0.5) }
                }
            }
            .background(SharePalette.surface, in: .rect(cornerRadius: 16))
            .clipShape(.rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(SharePalette.hairline, lineWidth: 1) }
        }
    }
}

/// Section header: 13pt semibold ink2, not uppercase.
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(.footnote, weight: .semibold)).foregroundStyle(SharePalette.ink2).textCase(nil)
    }
}

/// One face of the row of destinations with its name under it: an agent or a group chat. A fixed width, so the row never
/// changes size when a tile is picked.
private struct DestinationTile<Face: View>: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @ViewBuilder let face: Face

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                face
                Text(title)
                    .font(.system(.caption, weight: .medium))
                    .foregroundStyle(SharePalette.ink)
                    .lineLimit(1)
            }
            .frame(width: 76)
            .padding(.vertical, 8)
            .background(isOn ? SharePalette.fill : Color.clear, in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
