import SwiftUI
import UIKit

extension View {
    /// A phone on its side gives the keyboard more than half of the screen; what is left has to hold the composer, a
    /// suggestion list and the part of the transcript the reader is answering to. While the reader types there the
    /// navigation bar steps aside (as the toolbars of Safari do) and comes back with the keyboard. Portrait and every
    /// regular-height window keep the bar.
    func hidesBarWhileTyping(_ isTyping: Bool) -> some View {
        modifier(HidesBarWhileTyping(isTyping: isTyping))
    }
}

private struct HidesBarWhileTyping: ViewModifier {
    let isTyping: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// A hardware keyboard focuses the field without drawing a keyboard: the bar goes only for the one on the screen.
    @State private var keyboardUp = false

    private var hidden: Bool { isTyping && keyboardUp && verticalSizeClass == .compact }

    func body(content: Content) -> some View {
        content
            .toolbarVisibility(hidden ? .hidden : .automatic, for: .navigationBar)
            .animation(.smooth(duration: 0.25), value: hidden)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
    }
}
