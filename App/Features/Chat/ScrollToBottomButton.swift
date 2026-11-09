import SwiftUI

/// Floating "jump to latest" button. Status colours follow the app convention: a pulsing blue dot while the agent is
/// still replying (working), a neutral dot when a side answer (`/btw`, `/background`) arrived below the visible part.
/// Yellow is reserved for "needs your input".
struct ScrollToBottomButton: View {
    let isStreaming: Bool
    var hasNewCard = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay(alignment: .topTrailing) {
                    if isStreaming {
                        PulsingDot(color: Theme.working, size: 10)
                            .offset(x: -2, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .overlay(alignment: .topLeading) {
                    if hasNewCard {
                        Circle().fill(Theme.unread).frame(width: 12, height: 12)
                            .overlay(Circle().strokeBorder(.background, lineWidth: 2))
                            .offset(x: 2, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("chat.scrollToBottom")
    }

    private var label: String {
        let base = isStreaming ? "Scroll to latest, Hermes is replying" : "Scroll to latest"
        return hasNewCard ? "\(base), a new answer is below" : base
    }
}
