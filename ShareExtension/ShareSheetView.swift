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

/// What is shared, the message, and where it goes: the agents for a new chat, the recent chats, and the quiet way to open
/// the app instead.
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
                agents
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

    /// A Bot Chat, a group chat or an older chat picked under "More" is not among the agents or the three recents above,
    /// so the form would show no choice at all: it says where the share goes.
    private var showsChosenDestination: Bool {
        switch model.destination {
        case .newChat: false
        case let .chat(chat): !recents.contains { $0.id == chat.id }
        case .botChat, .room: true
        }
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

    private var agents: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("New chat with").padding(.horizontal, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.context.agents) { agent in
                        let choice = DestinationChoice.newChat(agent)
                        let isOn = model.destination == choice
                        Button { model.choose(choice) } label: {
                            VStack(spacing: 6) {
                                AgentAvatar(file: agent.avatarFile, name: agent.title, container: model.container, size: 44)
                                Text(agent.title)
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
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .accessibilityIdentifier(choice.rowIdentifier)
                    }
                }
            }
        }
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
