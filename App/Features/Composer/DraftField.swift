import SwiftUI

/// The text field alone: it reads the draft, so each keystroke re-evaluates only this leaf and not the whole composer
/// (glass container, attach menu, primary button).
///
/// iOS 26's `TextEditor` over an `AttributedString` is the one native editor that can style a stretch of what is being
/// typed (`TextField` only takes a `String`), so it keeps system editing: caret, selection, autocorrect, dictation, paste,
/// hardware keyboard. The model's draft stays a plain `String`; the highlights are attributes this view writes back after
/// each edit, and only when the marked stretches changed.
struct DraftField: View {
    @Bindable var model: ComposerViewModel
    var isFocused: FocusState<Bool>.Binding
    /// Hardware keys the composer reacts to (Return, Tab, arrows, Escape): the view decides, see `ComposerKeyRouter`.
    let onKey: (KeyPress) -> KeyPress.Result

    @State private var text = AttributedString()
    @State private var selection = AttributedTextSelection()
    /// The plain text last exchanged with the model, so an echo of our own write is not mistaken for an outside change.
    @State private var synced = ""
    /// What the editor's key handlers hold (see `KeyRelay`).
    @State private var keys = KeyRelay()

    var body: some View {
        // The mirror gives the field its height (1…6 lines, then the editor scrolls); the editor fills it.
        mirror
            .overlay {
                TextEditor(text: $text, selection: $selection)
                    .attributedTextFormattingDefinition(HighlightAttributes.self)
                    .scrollContentBackground(.hidden)
                    // A line with an emoji is taller than the mirror's: the editor reaches a little past the field, so the
                    // text never scrolls its first line out of view.
                    .contentMargins(.horizontal, 0, for: .scrollContent)
                    .contentMargins(.vertical, Self.slack, for: .scrollContent)
                    .focused(isFocused)
                    .padding(.horizontal, -Self.linePadding)
                    .padding(.vertical, -Self.slack)
                    // Return is acted on once per press; the arrows repeat while held. The handlers hold the relay only.
                    .onKeyPress(keys: [.return, .tab, .escape], phases: .down) { [keys] in keys($0) }
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { [keys] in keys($0) }
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("composer.text")
            }
            .overlay(alignment: .topLeading) {
                if synced.isEmpty {
                    Text(model.placeholder)
                        .foregroundStyle(.placeholder)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 8)
            .onAppear {
                keys.handler = onKey
                load(model.draft)
            }
            .onDisappear { keys.handler = nil }
            .onChange(of: text) { _, new in edited(new) }
            .onChange(of: model.draft) { _, draft in if draft != synced { load(draft) } }
            .onChange(of: model.suggestions?.catalogRevision) { restyle() }
    }

    private static let linePadding: CGFloat = 5
    private static let slack: CGFloat = 5

    private var mirror: some View {
        Text(synced.isEmpty || synced.hasSuffix("\n") ? synced + " " : synced)
            .lineLimit(1...6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .accessibilityHidden(true)
    }

    // MARK: Syncing

    /// The draft changed from outside the field (accepted suggestion, restored draft, cleared after send, dictation).
    private func load(_ draft: String) {
        synced = draft
        text = AttributedString(draft)
        selection = AttributedTextSelection(insertionPoint: text.endIndex)
        restyle()
    }

    /// The user edited the text (or only its attributes: typing next to a highlight inherits it).
    private func edited(_ new: AttributedString) {
        let plain = String(new.characters)
        if plain != synced {
            synced = plain
            model.draft = plain
        }
        restyle()
    }

    // MARK: Highlights

    /// Makes the editor's attributes say exactly what the draft needs: the base text colour everywhere (an attributed string
    /// without one is drawn black, unreadable in dark mode) and the highlight on the marked stretches. A no-op while they
    /// already do, which is nearly every keystroke.
    private func restyle() {
        let spans = model.suggestions?.highlights(in: synced) ?? []
        let wanted = spans.compactMap { span in Range(span.range, in: text).map { (span.kind, $0) } }
        guard !isStyled(as: wanted.map(\.1)) else { return }
        text.transform(updating: &selection) { string in
            string.foregroundColor = HighlightStyle.base
            string.backgroundColor = nil
            for (kind, range) in wanted {
                string[range].foregroundColor = HighlightStyle.text(for: kind)
                string[range].backgroundColor = HighlightStyle.background(for: kind)
            }
        }
    }

    /// Every run has a colour, and the runs with a wash are exactly `marked` (typing next to a highlight extends it, a
    /// paste or dictation arrives without a colour).
    private func isStyled(as marked: [Range<AttributedString.Index>]) -> Bool {
        var washed: [Range<AttributedString.Index>] = []
        for run in text.runs {
            guard run.foregroundColor != nil else { return false }
            if run.backgroundColor != nil { washed.append(run.range) }
        }
        return washed == marked
    }
}

/// How the editor's key handlers reach the composer. SwiftUI's rich-text editor leaks its environment (the attributed
/// string it edits references itself and keeps the `EnvironmentValues` it was made with, key-press handlers included), so
/// whatever a handler captures is never freed: a handler that held the composer view held the chat's model, and every
/// chat opened stayed in memory. The handlers hold this box instead, and the field empties it when it goes away.
@MainActor
final class KeyRelay {
    var handler: ((KeyPress) -> KeyPress.Result)?

    func callAsFunction(_ press: KeyPress) -> KeyPress.Result {
        handler?(press) ?? .ignored
    }
}

/// The only attributes the editor keeps: the two highlight colours. Bold, italic, underline and the fonts of a rich paste
/// are dropped, and the Format menu has nothing to offer, so the text stays the plain text it is sent as.
private struct HighlightAttributes: AttributeScope {
    let foregroundColor: AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute
    let backgroundColor: AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute
}

/// How the text looks: the label colour, and a highlighted stretch as tinted text on a faint tinted wash.
private enum HighlightStyle {
    static let base = Color(uiColor: .label)
    private static let lightText = UIColor(red: 0.55, green: 0.36, blue: 0, alpha: 1)
    private static let darkText = UIColor(red: 1, green: 0.749, blue: 0, alpha: 1)

    static func text(for kind: ComposerHighlight.Kind) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? darkText : lightText })
    }

    static func background(for kind: ComposerHighlight.Kind) -> Color {
        Color.accentColor.opacity(0.18)
    }
}
