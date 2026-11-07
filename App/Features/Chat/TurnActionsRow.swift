import SwiftUI
import UIKit

/// Icon buttons under a finished turn: Branch in new chat, Copy (checkmark feedback), Regenerate, and a "…" menu (Share,
/// Select Text). Small glyphs, 44 pt hit targets.
struct TurnActionsRow: View, Equatable {
    let turn: TurnActions
    let canRewind: Bool
    let onBranch: () -> Void
    let onRegenerate: () -> Void
    let onSelectText: (SelectableText) -> Void

    @State private var copied = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.turn == rhs.turn && lhs.canRewind == rhs.canRewind
    }

    var body: some View {
        HStack(spacing: 0) {
            button(
                "arrow.triangle.branch", "Branch in new chat", "chat.turn.branch",
                enabled: turn.rowID != nil || turn.isLast, action: onBranch
            )
            button(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy", "chat.turn.copy") {
                UIPasteboard.general.string = turn.text
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            button("arrow.clockwise", "Regenerate", "chat.turn.regenerate", enabled: canRewind, action: onRegenerate)
            Menu {
                ShareLink(item: turn.text) { Label("Share", systemImage: "square.and.arrow.up") }
                Button("Select Text", systemImage: "text.cursor") {
                    onSelectText(SelectableText(title: "Message", text: turn.text))
                }
            } label: {
                glyph("ellipsis")
            }
            .accessibilityLabel("More actions")
            .accessibilityIdentifier("chat.turn.more")
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.turn.actions")
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func button(
        _ symbol: String, _ label: String, _ id: String, enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { glyph(symbol) }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }
}
