import SwiftUI
import UIKit

/// Text handed to the "Select Text" sheet.
struct SelectableText: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var text: String
}

/// How a message looks in the long-press preview.
enum MessagePreviewStyle {
    case user
    case plain
}

/// The long-press menu of every transcript row that carries text: a compact, size-capped preview of the message and
/// Copy / Select Text / Share. The rows' own text is not selectable in place (a selection gesture on a row that tall
/// fights the scroll view and the menu); "Select Text" opens the full text in a sheet where selecting works properly.
private struct MessageMenu: ViewModifier {
    let text: String
    let title: String
    let style: MessagePreviewStyle
    let extraItems: [MessageMenuItem]
    let actions: [MessageMenuAction]
    let select: (SelectableText) -> Void

    func body(content: Content) -> some View {
        if text.isEmpty, extraItems.isEmpty, actions.isEmpty {
            content
        } else {
            content.contextMenu {
                if !text.isEmpty {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
                }
                ForEach(extraItems) { item in
                    Button(item.title, systemImage: item.systemImage) { UIPasteboard.general.string = item.text() }
                }
                ForEach(actions) { action in
                    Button(action.title, systemImage: action.systemImage, action: action.perform)
                        .disabled(!action.isEnabled)
                        .accessibilityIdentifier(action.identifier)
                }
                if !text.isEmpty {
                    Button("Select Text", systemImage: "selection.pin.in.out") {
                        select(SelectableText(title: title, text: text))
                    }
                    ShareLink(item: text) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            } preview: {
                MessagePreview(text: text, style: style)
            }
        }
    }
}

/// An extra "copy something else" item of a message menu (e.g. a tool call's full result).
struct MessageMenuItem: Identifiable {
    var title: String
    var systemImage: String
    var text: @MainActor () -> String
    var id: String { title }
}

/// A chat action in a message's menu (Edit & Resend, Regenerate, …).
struct MessageMenuAction: Identifiable {
    var title: String
    var systemImage: String
    var identifier: String
    var isEnabled = true
    var perform: () -> Void
    var id: String { title }
}

extension View {
    func messageMenu(
        text: String,
        title: String,
        style: MessagePreviewStyle = .plain,
        extraItems: [MessageMenuItem] = [],
        actions: [MessageMenuAction] = [],
        select: @escaping (SelectableText) -> Void
    ) -> some View {
        modifier(MessageMenu(text: text, title: title, style: style, extraItems: extraItems, actions: actions, select: select))
    }
}

/// The first lines of a message in a fixed-width card: what the system lifts when a (possibly screens-tall) message is
/// long-pressed.
struct MessagePreview: View {
    let text: String
    let style: MessagePreviewStyle

    static let lineLimit = 12
    /// Characters beyond which the preview is cut before it reaches the layout (a huge string is not laid out for 12 lines).
    static let characterLimit = 900

    static func excerpt(of text: String) -> String {
        let lines = text.split(separator: "\n", maxSplits: lineLimit, omittingEmptySubsequences: false)
        var excerpt = lines.prefix(lineLimit).joined(separator: "\n")
        if excerpt.count > characterLimit { excerpt = String(excerpt.prefix(characterLimit)) }
        return excerpt.count < text.count ? excerpt.trimmingCharacters(in: .whitespacesAndNewlines) + "…" : excerpt
    }

    var body: some View {
        Text(Self.excerpt(of: text))
            .font(style == .user ? .body : .callout)
            .lineLimit(Self.lineLimit)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(width: 300, alignment: .leading)
            .background(style == .user ? Theme.userBubble : Color(.secondarySystemBackground))
    }
}

/// Full text of one message in a sheet, selectable like any text view (handles, select all, copy).
struct SelectTextSheet: View {
    let item: SelectableText
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableTextView(text: item.text)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("selectText.done")
                    }
                }
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("selectText.sheet")
    }
}

/// A read-only, selectable `UITextView`.
private struct SelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
        view.accessibilityIdentifier = "selectText.text"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}
