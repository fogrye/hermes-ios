import SwiftUI

/// Floating "jump to latest" button with a pulsing dot while the turn is still streaming.
struct ScrollToBottomButton: View {
    let isStreaming: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay(alignment: .topTrailing) {
                    if isStreaming {
                        PulsingDot(color: .accentColor, size: 10)
                            .offset(x: -2, y: 2)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isStreaming ? "Scroll to latest, Hermes is replying" : "Scroll to latest")
        .accessibilityIdentifier("chat.scrollToBottom")
    }
}
