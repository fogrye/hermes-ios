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
                    ChatListView(model: session.chatList)
                        .reconnectingBanner(session.isReconnecting)
                        .chatDestinations(session: session)
                }
            }
            .accessibilityIdentifier("tab.chats")

            Tab("Bots", systemImage: "person.2", value: AppTab.bots) {
                NavigationStack {
                    BotsView(model: session.bots)
                        .reconnectingBanner(session.isReconnecting)
                        .chatDestinations(session: session)
                }
            }
            .accessibilityIdentifier("tab.bots")

            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack {
                    SettingsView(model: session.settings, connectionState: session.connectionState)
                        .reconnectingBanner(session.isReconnecting)
                }
            }
            .accessibilityIdentifier("tab.settings")
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

/// Builds the chat screen for a `ChatTarget`. The model is created exactly once per pushed screen, on first
/// appearance: the navigation destination closure re-runs whenever the tab view re-renders, so nothing is built in `init`.
struct ChatScreen: View {
    let target: ChatTarget
    let session: AppSession
    @State private var model: ChatViewModel?

    var body: some View {
        Group {
            if let model {
                ChatView(model: model)
            } else {
                Color(.systemBackground)
            }
        }
        .task {
            if model == nil { model = session.makeChatViewModel(for: target) }
        }
    }
}

extension View {
    /// Registers `ChatTarget` navigation for the enclosing stack.
    func chatDestinations(session: AppSession) -> some View {
        navigationDestination(for: ChatTarget.self) { target in
            ChatScreen(target: target, session: session)
        }
    }

    /// A slim "Reconnecting to Hermes…" capsule below the navigation bar while the socket is retrying.
    func reconnectingBanner(_ isReconnecting: Bool) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if isReconnecting {
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Reconnecting to Hermes…")
                        .font(.footnote.weight(.medium))
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.s)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, Theme.Spacing.xs)
                .frame(maxWidth: .infinity)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier("connection.banner")
            }
        }
        .animation(.snappy, value: isReconnecting)
    }
}
