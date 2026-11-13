import SwiftUI
import UIKit

/// The text field alone: it reads the draft, so each keystroke re-evaluates only this leaf and not the whole composer
/// (glass container, attach menu, primary button).
///
/// The editor is our own `ComposerTextView` (a `UITextView`), not SwiftUI's rich `TextEditor`: that one keeps the
/// environment it was made with alive after its screen is gone, so every chat that was opened stayed in memory. The text
/// view owns the text; this view only forwards it to the model (`textViewDidChange`) and takes outside changes (an accepted
/// suggestion, a restored draft, a cleared field, dictation) back in, writing the text only when it differs from what the
/// view already shows, so there is no feedback loop and the caret stays where it is.
///
/// The text view holds no SwiftUI state: the coordinator keeps the model weakly, the key handler and the focus setter are
/// closures that `dismantleUIView` drops.
struct DraftField: View {
    @Bindable var model: ComposerViewModel
    /// Whether the text view is first responder, in both directions: `true` focuses it, ending the edit sets `false`.
    @Binding var isFocused: Bool
    /// Hardware keys the composer reacts to (Return, Tab, arrows, Escape): the view decides, see `ComposerKeyRouter`.
    let onKey: (ComposerKey, EventModifiers) -> Bool

    var body: some View {
        DraftTextView(
            model: model, text: model.draft, placeholder: model.placeholder,
            catalogRevision: model.suggestions?.catalogRevision ?? 0, isFocused: $isFocused, onKey: onKey
        )
        .padding(.vertical, ComposerTextView.verticalInset)
        .frame(maxWidth: .infinity)
        // A tap in the padding above or below the text puts the caret in the field, as it did when the padding was the text
        // view's own.
        .background(Color.clear.contentShape(.rect).onTapGesture { isFocused = true })
    }
}

private struct DraftTextView: UIViewRepresentable {
    let model: ComposerViewModel
    let text: String
    let placeholder: String
    /// A catalog arriving makes a draft that opens with a command a command: its highlight is decided again.
    let catalogRevision: Int
    @Binding var isFocused: Bool
    let onKey: (ComposerKey, EventModifiers) -> Bool
    /// A phone on its side (compact height) leaves the transcript little room above the keyboard: the field grows less.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var visibleLines: Int {
        verticalSizeClass == .compact ? ComposerTextView.compactMaxLines : ComposerTextView.maxLines
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ComposerTextView {
        let view = ComposerTextView()
        view.delegate = context.coordinator
        view.visibleLines = visibleLines
        context.coordinator.model = model
        // The first frame already has the draft, its highlights and its height.
        view.text = text
        view.placeholder = placeholder
        view.textDidChange()
        context.coordinator.restyle(view)
        context.coordinator.styledRevision = catalogRevision
        return view
    }

    func updateUIView(_ view: ComposerTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.model = model
        coordinator.setFocused = { [binding = $isFocused] in binding.wrappedValue = $0 }
        view.onKey = onKey
        view.visibleLines = visibleLines
        view.placeholder = placeholder

        if view.text != text {
            // An outside change (an echo of our own write is equal and never gets here). The caret goes to the end.
            if view.markedTextRange != nil { view.unmarkText() }
            view.text = text
            view.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            view.textDidChange()
            coordinator.restyle(view)
            coordinator.styledRevision = catalogRevision
        } else if coordinator.styledRevision != catalogRevision {
            coordinator.restyle(view)
            coordinator.styledRevision = catalogRevision
        }
        view.wantsFocus = isFocused
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: ComposerTextView, context: Context) -> CGSize? {
        let proposed = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let width = proposed ?? (view.bounds.width > 0 ? view.bounds.width : 280)
        return CGSize(width: width, height: view.height(fitting: width))
    }

    static func dismantleUIView(_ view: ComposerTextView, coordinator: Coordinator) {
        view.onKey = nil
        view.delegate = nil
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        weak var model: ComposerViewModel?
        var setFocused: ((Bool) -> Void)?
        var styledRevision = 0

        func detach() {
            model = nil
            setFocused = nil
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let view = textView as? ComposerTextView else { return }
            view.textDidChange()
            let text = view.text ?? ""
            if let model, model.draft != text { model.draft = text }
            restyle(view)
        }

        func textViewDidBeginEditing(_ textView: UITextView) { setFocused?(true) }

        func textViewDidEndEditing(_ textView: UITextView) { setFocused?(false) }

        /// Marks the draft's highlights: `/command`, `@agent`, `@file:`.
        func restyle(_ view: ComposerTextView) {
            let text = view.text ?? ""
            let spans = model?.suggestions?.highlights(in: text) ?? []
            view.setHighlights(spans.map { NSRange($0.range, in: text) })
        }
    }
}
