import SwiftUI

/// Opens a chat from inside a chat (`/new`, "Branch Chat"): pushed onto the stack the chat sits in.
struct OpenChatAction {
    /// `replacingCurrent`: the new chat takes the place of the one that opens it (`/new`).
    var perform: @MainActor (_ target: ChatTarget, _ replacingCurrent: Bool) -> Void

    @MainActor func callAsFunction(_ target: ChatTarget, replacingCurrent: Bool = false) {
        perform(target, replacingCurrent)
    }
}

extension EnvironmentValues {
    @Entry var openChat = OpenChatAction { _, _ in }
}
