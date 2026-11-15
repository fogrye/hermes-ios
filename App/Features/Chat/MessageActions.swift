import SwiftUI
import UIKit

/// A small glyph with a 44 pt hit target: the look of every button of the rows under a message.
struct MessageActionGlyph: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// One icon button of a message's action row.
struct MessageActionButton: View {
    let symbol: String
    let label: String
    let identifier: String
    var isEnabled = true
    /// A pill with this title instead of the bare glyph (the row under the user's bubble).
    var pill: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let pill {
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 14)).contentTransition(.symbolEffect(.replace))
                    Text(pill).font(.system(.footnote, weight: .medium))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 34)
                .background(Theme.fill, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            } else {
                MessageActionGlyph(symbol: symbol)
            }
        }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.4)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }
}

/// Copies a message's whole text; the glyph turns into a checkmark for a moment. The text is worked out on the tap.
struct MessageCopyButton: View {
    let text: () -> String
    let identifier: String
    var pill: String?

    @State private var copied = false

    var body: some View {
        MessageActionButton(
            symbol: copied ? "checkmark" : "doc.on.doc", label: copied ? "Copied" : "Copy", identifier: identifier,
            pill: pill.map { _ in copied ? "Copied" : "Copy" }
        ) {
            UIPasteboard.general.string = text()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }
}

/// Shares a message's whole text through the system share sheet. The text is worked out on the tap.
struct MessageShareButton: View {
    let text: () -> String
    let identifier: String
    var pill: String?

    var body: some View {
        MessageActionButton(symbol: "square.and.arrow.up", label: "Share", identifier: identifier, pill: pill) {
            guard let top = InAppBrowser.topViewController() else { return }
            let controller = UIActivityViewController(activityItems: [text()], applicationActivities: nil)
            controller.popoverPresentationController?.sourceView = top.view
            top.present(controller, animated: true)
        }
    }
}

/// The row under a message the user tapped: Copy, Edit & Resend and Share (the long press selects text in place, so the
/// message's own actions live here, as the turn row does for a reply).
struct UserMessageActionsRow: View {
    let text: String
    let canEdit: Bool
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            MessageCopyButton(text: { text }, identifier: "chat.message.copy", pill: "Copy")
            MessageActionButton(
                symbol: "pencil", label: "Edit & Resend", identifier: "chat.message.edit", isEnabled: canEdit, pill: "Edit & Resend",
                action: onEdit
            )
            MessageShareButton(text: { text }, identifier: "chat.message.share", pill: "Share")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.message.actions")
    }
}
