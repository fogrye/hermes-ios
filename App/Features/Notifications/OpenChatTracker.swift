import SwiftUI

/// Which chats and group chats are in front of the user right now. A notification for one of them is not wanted: the app
/// swallows it when it arrives (`NotificationRouter.presentation`) and tells the server's plugin (`open_sessions` of the
/// foreground lease), which then does not send it at all.
///
/// A chat screen reports itself with `shown` / `hidden` (`.reportsOpenChat`). The id is asked for when it is needed, not
/// when the screen appears: a new chat only learns its stored session id once its first message went out.
@MainActor
final class OpenChatTracker {
    private struct Entry {
        weak var token: AnyObject?
        let id: () -> String?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    /// The set of open chats changed (the server's lease says so at once, not at its next renewal).
    var onChange: (@MainActor () -> Void)?
    /// A chat came to the front: what the notification center still shows for it can go.
    var onShown: (@MainActor (String) -> Void)?
    /// The same moment, for the chat's finished Live Activity (`onShown` is the notification registry's).
    var onLooked: (@MainActor (String) -> Void)?

    func shown(_ token: AnyObject, id: @escaping () -> String?) {
        entries[ObjectIdentifier(token)] = Entry(token: token, id: id)
        if let current = id() {
            onShown?(current)
            onLooked?(current)
        }
        onChange?()
    }

    func hidden(_ token: AnyObject) {
        guard entries.removeValue(forKey: ObjectIdentifier(token)) != nil else { return }
        onChange?()
    }

    /// A screen's id became known (a new chat's first message).
    func changed() {
        onChange?()
        for id in openIDs {
            onShown?(id)
            onLooked?(id)
        }
    }

    /// The ids of the chats in front of the user, in a stable order.
    var openIDs: [String] {
        entries = entries.filter { $0.value.token != nil }
        return Set(entries.values.compactMap { $0.id() }.filter { !$0.isEmpty }).sorted()
    }

    func isOpen(_ id: String) -> Bool { openIDs.contains(id) }
}

/// Reports a screen to the tracker for as long as it is on screen.
private struct ReportsOpenChat: ViewModifier {
    let tracker: OpenChatTracker?
    let id: () -> String?
    @State private var token = Token()

    final class Token {}

    func body(content: Content) -> some View {
        content
            .onAppear { tracker?.shown(token, id: id) }
            .onDisappear { tracker?.hidden(token) }
    }
}

extension View {
    /// `id` must not hold the screen's model strongly (the tracker outlives the screen): capture it weakly.
    func reportsOpenChat(to tracker: OpenChatTracker?, id: @escaping () -> String?) -> some View {
        modifier(ReportsOpenChat(tracker: tracker, id: id))
    }
}
