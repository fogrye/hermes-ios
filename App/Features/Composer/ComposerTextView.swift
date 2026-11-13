import SwiftUI
import UIKit

/// The composer's editor: a plain `UITextView` that grows from one line to `maxLines` and then scrolls, shows a
/// placeholder while empty, marks the stretches the app acts on (`/command`, `@agent`, `@file:`) through `textStorage`
/// attributes, and hands the hardware keys the composer owns (Return, Tab, Escape, the arrows) to `onKey`.
///
/// It replaces SwiftUI's rich `TextEditor`, which keeps the environment it was made with alive and with it every screen
/// the environment points at (see `ChatLeakTests`). Nothing here references SwiftUI state: the owner sets `onKey` and
/// clears it again in `dismantleUIView`.
final class ComposerTextView: UITextView {
    /// The tallest the field grows (lines), upright; a phone on its side has half the height and a keyboard on top of it, so
    /// there the field stops at `compactMaxLines` and scrolls (`visibleLines`).
    static let maxLines = 6
    static let compactMaxLines = 2

    /// How many lines the field grows to before it scrolls: `maxLines`, or `compactMaxLines` in a compact-height window.
    var visibleLines = ComposerTextView.maxLines {
        didSet { if visibleLines != oldValue { setNeedsLayout() } }
    }
    /// Space above and below the field (the old field's padding). The owner pads it around the view (`DraftField`): as the
    /// text container's inset it scrolled with the text, and a field scrolled to its end showed the bottom of the line above
    /// in its top padding (a half-cut line, and a window of two lines and a bit).
    static let verticalInset: CGFloat = 8

    /// A hardware key the composer owns. Answers true when it acted on the key; false hands it to the system (a new line
    /// for Shift-Return, the caret for the arrows).
    var onKey: ((ComposerKey, EventModifiers) -> Bool)?

    var placeholder: String {
        get { placeholderLabel.text ?? "" }
        set { if placeholderLabel.text != newValue { placeholderLabel.text = newValue } }
    }

    private let placeholderLabel = UILabel()
    /// Presses `onKey` took: their release and cancellation are not the text system's either.
    private var swallowed: Set<UIPress> = []
    private var metrics: (font: UIFont, first: CGFloat, pitch: CGFloat)?

    /// The placeholder shows while the field is empty.
    var showsPlaceholder: Bool { !placeholderLabel.isHidden }

    /// Whether the owner wants the keyboard in this field. Applied once the view is in a window (and later, when it gets
    /// there); the owner learns of the user's own focus changes from the delegate.
    var wantsFocus = false {
        didSet {
            guard wantsFocus != oldValue else { return }
            Task { @MainActor [weak self] in self?.syncFocus() }
        }
    }

    private func syncFocus() {
        guard window != nil, wantsFocus != isFirstResponder else { return }
        if wantsFocus { becomeFirstResponder() } else { resignFirstResponder() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if wantsFocus { Task { @MainActor [weak self] in self?.syncFocus() } }
    }

    init() {
        super.init(frame: .zero, textContainer: nil)
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        textColor = .label
        backgroundColor = .clear
        isOpaque = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = false
        isScrollEnabled = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        // Plain text only: no Format menu in the edit menu, and a rich paste arrives as the plain text it is sent as.
        allowsEditingTextAttributes = false
        isAccessibilityElement = true
        accessibilityLabel = "Message"
        accessibilityIdentifier = "composer.text"
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 1
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Layout

    /// One line … `maxLines` lines of text, plus the insets. A line is as tall as the text system lays it out (taller than
    /// the font's `lineHeight`), measured once per font on a view that is never shown.
    func height(fitting width: CGFloat) -> CGFloat {
        let (first, pitch) = lineMetrics()
        let content = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return min(max(content, first), first + pitch * CGFloat(visibleLines - 1))
    }

    /// The height of a field with one line of text, and what each further line adds.
    private func lineMetrics() -> (first: CGFloat, pitch: CGFloat) {
        let font = font ?? .preferredFont(forTextStyle: .body)
        if let cached = metrics, cached.font == font { return (cached.first, cached.pitch) }
        let ruler = UITextView()
        ruler.font = font
        ruler.textContainerInset = textContainerInset
        ruler.textContainer.lineFragmentPadding = textContainer.lineFragmentPadding
        let limit = CGSize(width: 1000, height: CGFloat.greatestFiniteMagnitude)
        ruler.text = "A"
        let first = ruler.sizeThatFits(limit).height
        ruler.text = "A\nA"
        let pitch = ruler.sizeThatFits(limit).height - first
        metrics = (font, first, pitch)
        return (first, pitch)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let line = placeholderLabel.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        placeholderLabel.frame = CGRect(x: 0, y: textContainerInset.top, width: bounds.width, height: line)
        guard bounds.width > 0 else { return }
        // Scroll only when the text outgrew the field (6 lines); a field that fits never scrolls under the caret.
        let content = sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        let overflows = content > bounds.height + 0.5
        if isScrollEnabled != overflows {
            isScrollEnabled = overflows
            if overflows { scrollRangeToVisible(selectedRange) }
        }
    }

    /// The text changed (by the user or from outside): the placeholder follows, and the scrolling is decided again in the
    /// next layout pass even when the field's height did not change (a seventh line).
    func textDidChange() {
        placeholderLabel.isHidden = !text.isEmpty
        setNeedsLayout()
    }

    // MARK: Highlights

    /// Makes the marked stretches exactly `wanted` (UTF-16 ranges). Reads the marker's runs, so a keystroke that changed
    /// nothing costs one pass over a handful of runs and touches no attribute; one that did touches only the tokens that
    /// were marked or are now. Left alone while a word is being composed (marked text).
    func setHighlights(_ wanted: [NSRange]) {
        guard markedTextRange == nil else { return }
        let wanted = Self.merged(wanted)
        var current: [NSRange] = []
        textStorage.enumerateAttribute(.composerHighlight, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            if value != nil { current.append(range) }
        }
        if current != wanted {
            textStorage.beginEditing()
            for range in current where !wanted.contains(range) {
                textStorage.removeAttribute(.composerHighlight, range: range)
                textStorage.removeAttribute(.backgroundColor, range: range)
                textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: range)
            }
            for range in wanted where !current.contains(range) {
                textStorage.addAttributes(ComposerHighlightStyle.attributes, range: range)
            }
            textStorage.endEditing()
        }
        // The next character is plain text, never an extension of the token before the caret.
        typingAttributes = [.font: font ?? .preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label]
    }

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) where range.length > 0 {
            if let last = result.last, NSMaxRange(last) >= range.location {
                let end = max(NSMaxRange(last), NSMaxRange(range))
                result[result.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                result.append(range)
            }
        }
        return result
    }

    // MARK: Edit menu

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        builder.remove(menu: .format)
    }

    // MARK: Hardware keys

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var system = presses
        // While a word is composed (Japanese, Chinese, accent popups) the input method owns Return, Escape and the arrows:
        // Return confirms the word instead of sending.
        if markedTextRange == nil {
            for press in presses {
                guard let key = press.key, let composerKey = ComposerKey(keyCode: key.keyCode),
                      onKey?(composerKey, EventModifiers(key.modifierFlags)) == true else { continue }
                swallowed.insert(press)
                system.remove(press)
            }
        }
        if !system.isEmpty { super.pressesBegan(system, with: event) }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let system = presses.subtracting(swallowed)
        if !system.isEmpty { super.pressesChanged(system, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let system = presses.subtracting(swallowed)
        swallowed.subtract(presses)
        if !system.isEmpty { super.pressesEnded(system, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let system = presses.subtracting(swallowed)
        swallowed.subtract(presses)
        if !system.isEmpty { super.pressesCancelled(system, with: event) }
    }
}

extension ComposerKey {
    init?(keyCode: UIKeyboardHIDUsage) {
        switch keyCode {
        case .keyboardReturnOrEnter, .keypadEnter: self = .return
        case .keyboardTab: self = .tab
        case .keyboardUpArrow: self = .up
        case .keyboardDownArrow: self = .down
        case .keyboardEscape: self = .escape
        default: return nil
        }
    }
}

extension EventModifiers {
    init(_ flags: UIKeyModifierFlags) {
        var modifiers: EventModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        self = modifiers
    }
}

extension NSAttributedString.Key {
    /// Marks a stretch the composer highlights, so the next pass can find what it set without comparing colours.
    static let composerHighlight = NSAttributedString.Key("xyz.kuvshynov.hermes.composerHighlight")
}

/// How a marked stretch looks: tinted text on a faint tinted wash (a darker amber in light mode, readable on the glass).
private enum ComposerHighlightStyle {
    private static let lightText = UIColor(red: 0.55, green: 0.36, blue: 0, alpha: 1)
    private static let darkText = UIColor(red: 1, green: 0.749, blue: 0, alpha: 1)

    static let attributes: [NSAttributedString.Key: Any] = [
        .composerHighlight: true,
        .foregroundColor: UIColor { $0.userInterfaceStyle == .dark ? darkText : lightText },
        .backgroundColor: UIColor.tintColor.withAlphaComponent(0.18),
    ]
}
