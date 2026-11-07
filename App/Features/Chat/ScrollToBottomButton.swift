import SwiftUI

/// Floating "jump to latest" button with a pulsing dot while the turn is still streaming, and a badge on its other corner
/// while a side answer (`/btw`, `/background`) has arrived below the visible part of the transcript.
struct ScrollToBottomButton: View {
    let isStreaming: Bool
    var hasNewCard = false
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
                .overlay(alignment: .topLeading) {
                    if hasNewCard {
                        Circle().fill(.orange).frame(width: 12, height: 12)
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
