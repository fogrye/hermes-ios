import SwiftUI

/// Icon buttons under a finished turn: Branch in new chat, Copy (checkmark feedback), Regenerate, Share and, when the turn
/// made or was given something, Artifacts. Small glyphs, 44 pt hit targets. The reply's text is selected in place (long
/// press); these act on the whole turn.
struct TurnActionsRow: View, Equatable {
    let turn: TurnActions
    let canRewind: Bool
    /// The turn's text, worked out when Copy or Share is tapped (never while the row is built).
    let text: () -> String
    let onBranch: () -> Void
    let onRegenerate: () -> Void
    /// Nil when Read aloud is unavailable (no voice support on this server): the button is then not drawn.
    let onReadAloud: (() -> Void)?
    let isReadingAloud: Bool
    let onArtifacts: () -> Void
    /// Whether `onReadAloud` is set, kept as a value so `==` can compare it off the main actor.
    private let offersReadAloud: Bool

    init(
        turn: TurnActions,
        canRewind: Bool,
        text: @escaping () -> String,
        onBranch: @escaping () -> Void,
        onRegenerate: @escaping () -> Void,
        onReadAloud: (() -> Void)?,
        isReadingAloud: Bool,
        onArtifacts: @escaping () -> Void
    ) {
        self.turn = turn
        self.canRewind = canRewind
        self.text = text
        self.onBranch = onBranch
        self.onRegenerate = onRegenerate
        self.onReadAloud = onReadAloud
        self.isReadingAloud = isReadingAloud
        self.onArtifacts = onArtifacts
        offersReadAloud = onReadAloud != nil
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.turn == rhs.turn && lhs.canRewind == rhs.canRewind && lhs.isReadingAloud == rhs.isReadingAloud
            && lhs.offersReadAloud == rhs.offersReadAloud
    }

    var body: some View {
        HStack(spacing: 0) {
            MessageActionButton(
                symbol: "arrow.triangle.branch", label: "Branch in new chat", identifier: "chat.turn.branch",
                isEnabled: turn.rowID != nil || turn.isLast, action: onBranch
            )
            MessageCopyButton(text: text, identifier: "chat.turn.copy")
            if let onReadAloud {
                MessageActionButton(
                    symbol: isReadingAloud ? "stop.circle" : "speaker.wave.2",
                    label: isReadingAloud ? "Stop reading" : "Read aloud", identifier: "chat.turn.readAloud",
                    action: onReadAloud
                )
            }
            MessageActionButton(
                symbol: "arrow.clockwise", label: "Regenerate", identifier: "chat.turn.regenerate", isEnabled: canRewind,
                action: onRegenerate
            )
            MessageShareButton(text: text, identifier: "chat.turn.share")
            if turn.artifactCount > 0 {
                MessageActionButton(
                    symbol: "square.stack.3d.up",
                    label: turn.artifactCount == 1 ? "1 artifact from this turn" : "\(turn.artifactCount) artifacts from this turn",
                    identifier: "chat.turn.artifacts", action: onArtifacts
                )
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.ink3)
        .opacity(turn.isPending ? 0 : 1)
        .animation(.easeOut(duration: 0.25), value: turn.isPending)
        .allowsHitTesting(!turn.isPending)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.turn.actions")
        .accessibilityHidden(turn.isPending)
    }
}
