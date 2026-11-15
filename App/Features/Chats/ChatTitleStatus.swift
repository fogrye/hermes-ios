import SwiftUI

/// What the Chats title carries under it: the server and its connection (a green dot and the host), or the state while the
/// socket is not connected (a spinner and "connecting…").
enum ChatTitleStatus: Equatable {
    case server(host: String, connected: Bool)
    case connecting
    case text(String)

    @MainActor @ViewBuilder var label: some View {
        switch self {
        case .connecting:
            // The text carries the baseline (the title's row aligns on it); the spinner is drawn beside it.
            Text("connecting…").foregroundStyle(Theme.ink2)
                .padding(.leading, 18)
                .overlay(alignment: .leading) { ProgressView().controlSize(.mini).frame(width: 12, height: 12) }
                .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chats.connecting")
        case let .text(text):
            Text(text).foregroundStyle(Theme.ink2).accessibilityIdentifier("chats.connecting")
        case let .server(host, connected):
            Text(host).foregroundStyle(Theme.ink3)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Circle().fill(connected ? Color(hex: "#22A06B") ?? .green : Theme.ink3.opacity(0.5)).frame(width: 6, height: 6)
                }
                .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chats.server")
        }
    }
}
