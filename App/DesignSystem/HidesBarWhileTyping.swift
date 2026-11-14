import SwiftUI
import UIKit

extension View {
    /// A phone on its side gives the keyboard more than half of the screen; what is left has to hold the composer, a
    /// suggestion list and the part of the transcript the reader is answering to. While the reader types there the
    /// navigation bar steps aside (as the toolbars of Safari do) and comes back with the keyboard. Portrait and every
    /// regular-height window keep the bar.
    func hidesBarWhileTyping(_ isTyping: Bool) -> some View {
        modifier(HidesBarWhileTyping(isTyping: { isTyping }))
    }

    /// The same, for a screen that must not be re-evaluated when focus moves with the keyboard's first frame (its toolbar,
    /// sheets and composer with it): `isTyping` is read inside the modifier, and only upright-never (not at all in a
    /// regular-height window).
    func hidesBarWhileTyping(reading isTyping: @escaping () -> Bool) -> some View {
        modifier(HidesBarWhileTyping(isTyping: isTyping))
    }
}

private struct HidesBarWhileTyping: ViewModifier {
    let isTyping: () -> Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// A hardware keyboard focuses the field without drawing a keyboard: the bar goes only for the one on the screen.
    @State private var keyboardUp = false

    private var hidden: Bool { verticalSizeClass == .compact && keyboardUp && isTyping() }

    func body(content: Content) -> some View {
        content
            .toolbarVisibility(hidden ? .hidden : .automatic, for: .navigationBar)
            .animation(.smooth(duration: 0.25), value: hidden)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }
}
