import SwiftUI

/// Opens a chat from inside a chat (`/new`, "Branch Chat", "Forked from …"): pushed onto the stack the chat sits in.
struct OpenChatAction {
    enum Mode {
        /// On top of the current screen.
        case push
        /// In the place of the current screen (`/new`).
        case replaceCurrent
        /// Back to the screen that already shows this chat when the stack has one (the way back to the chat a fork came
        /// from), else in the place of the current screen: either way back never leads to the fork again.
        case revealOrReplace
    }

    var perform: @MainActor (_ target: ChatTarget, _ mode: Mode) -> Void

    @MainActor func callAsFunction(_ target: ChatTarget, replacingCurrent: Bool = false) {
        perform(target, replacingCurrent ? .replaceCurrent : .push)
    }

    /// The chat a fork was branched from.
    @MainActor func revealOrReplace(_ target: ChatTarget) {
        perform(target, .revealOrReplace)
    }
}

extension EnvironmentValues {
    @Entry var openChat = OpenChatAction { _, _ in }
}
