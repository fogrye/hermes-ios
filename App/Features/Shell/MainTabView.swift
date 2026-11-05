import HermesCore
import SwiftUI

enum AppTab: Hashable {
    case chats, bots, settings
}

/// The signed-in shell: Chats / Bots / Settings, each in its own navigation stack.
struct MainTabView: View {
    let session: AppSession
    @State private var selection: AppTab = .chats

    var body: some View {
        TabView(selection: $selection) {
            Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: AppTab.chats) {
                NavigationStack {
                    ChatListView(model: session.chatList, isActive: selection == .chats)
                        .reconnectingBanner(session.isReconnecting)
                        .chatDestinations(session: session)
                }
            }
            .accessibilityIdentifier("tab.chats")

            Tab("Bots", systemImage: "person.2", value: AppTab.bots) {
                NavigationStack {
                    BotsView(model: session.bots, isActive: selection == .bots)
                        .reconnectingBanner(session.isReconnecting)
                        .chatDestinations(session: session)
                }
            }
            .accessibilityIdentifier("tab.bots")

            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack {
                    SettingsView(model: session.settings, bots: session.bots, connectionState: session.connectionState)
                        .reconnectingBanner(session.isReconnecting)
                        .agentDestinations(session: session)
                }
            }
            .accessibilityIdentifier("tab.settings")
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

/// Builds the chat screen for a `ChatTarget`, with its view model, in the very first frame of the push: the navigation
/// title, toolbar and (for a chat seen before) the transcript are all there while the screen slides in.
///
/// The navigation destination closure re-runs whenever the tab view re-renders, so this view is created many times
/// per push; the model is created lazily by the first `body` and kept by `holder` (`@State`), which makes it exactly
/// one model per pushed screen. Only the empty holder is allocated per `init`.
struct ChatScreen: View {
    let target: ChatTarget
    let session: AppSession
    @State private var holder = ChatModelHolder()

    var body: some View {
        ChatView(model: holder.model { session.makeChatViewModel(for: target) })
    }
}

/// Creates a pushed chat's view model on first use and hands the same one back afterwards.
@MainActor
final class ChatModelHolder {
    private var created: ChatViewModel?

    func model(make: () -> ChatViewModel) -> ChatViewModel {
        if let created { return created }
        let model = make()
        created = model
        return model
    }
}

extension View {
    /// Registers `ChatTarget` navigation for the enclosing stack.
    func chatDestinations(session: AppSession) -> some View {
        navigationDestination(for: ChatTarget.self) { target in
            ChatScreen(target: target, session: session)
        }
    }

    /// A slim "Reconnecting to Hermes…" capsule below the navigation bar while the socket is retrying. It floats over
    /// the content (an overlay, not an inset), so showing and hiding it never moves the layout underneath.
    func reconnectingBanner(_ isReconnecting: Bool) -> some View {
        overlay(alignment: .top) {
            if isReconnecting {
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Reconnecting to Hermes…")
                        .font(.footnote.weight(.medium))
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.s)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, Theme.Spacing.xs)
                .frame(maxWidth: .infinity)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
                .accessibilityIdentifier("connection.banner")
            }
        }
        .animation(.snappy, value: isReconnecting)
    }
}
