import UIKit

/// The few places a hardware key has to reach into the field that has focus (the SwiftUI `TextEditor`'s text view).
@MainActor
enum HardwareKeyboard {
    @MainActor
    private final class Probe: NSObject {
        static weak var found: UIResponder?
    }

    static var firstResponder: UIResponder? {
        Probe.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.hermesReportFirstResponder), to: nil, from: nil, for: nil)
        return Probe.found
    }

    /// Return on a word that is still being composed (marked text: Japanese, Chinese, accent popups) confirms the word.
    /// True when it did, so the caller does not send.
    static func commitMarkedText() -> Bool {
        guard let input = firstResponder as? UITextInput, input.markedTextRange != nil else { return false }
        input.unmarkText()
        return true
    }

    fileprivate static func report(_ responder: UIResponder) {
        Probe.found = responder
    }
}

extension UIResponder {
    @objc fileprivate func hermesReportFirstResponder() {
        HardwareKeyboard.report(self)
    }
}
