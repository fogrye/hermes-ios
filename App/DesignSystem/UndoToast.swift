import SwiftUI

/// "Chat deleted · Undo": a glass capsule at the bottom of a list screen for the length of an `UndoWindow`.
struct UndoToast: View {
    let message: String
    /// Fills the width it is given (Chats: left 20 to right 88), the label taking the room and Undo at the trailing end.
    var stretch = false
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: message.localizedCaseInsensitiveContains("delete") ? "trash" : "archivebox")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.ink)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(.subheadline, weight: .medium))
                .foregroundStyle(Theme.ink)
                .fadeTruncation()
                .lineLimit(1)
                .frame(maxWidth: stretch ? .infinity : nil, alignment: .leading)
            Button("Undo", action: undo)
                .font(.system(.subheadline, weight: .semibold))
                .buttonStyle(.plain)
                // Ink-filled capsule, label in the opposite tone (white in light mode).
                .foregroundStyle(Color(.systemBackground))
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Theme.ink, in: .capsule)
                .contentShape(.capsule)
                .accessibilityIdentifier("undo.toast.undo")
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(maxWidth: stretch ? .infinity : nil)
        .frame(height: 48)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undo.toast")
    }
}

private struct UndoToastModifier: ViewModifier {
    let window: UndoWindow
    /// Space kept free on each side (a floating button that shares the bottom edge).
    let sideClearance: CGFloat
    /// Set when a floating button shares the bottom edge: the toast then sits on the leading side and stops this far from the
    /// trailing edge.
    let trailingClearance: CGFloat?
    let bottomInset: CGFloat

    func body(content: Content) -> some View {
        content
            // An overlay: the list underneath keeps its size and position while the toast comes and goes.
            .overlay(alignment: .bottom) {
                if let notice = window.notice {
                    UndoToast(message: notice.message, stretch: trailingClearance != nil) { window.undo(notice.id) }
                        .id(notice.id)
                        .frame(maxWidth: .infinity, alignment: trailingClearance == nil ? .center : .leading)
                        .padding(.leading, sideClearance)
                        .padding(.trailing, trailingClearance ?? sideClearance)
                        .padding(.bottom, bottomInset)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onAppear { AccessibilityNotification.Announcement(notice.message).post() }
                }
            }
            .animation(.snappy, value: window.notice)
            // What the user took out of a list must reach the server when the toast cannot be answered any more.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                Self.flushInBackground(window)
            }
            .onDisappear { Task { await window.flush() } }
    }

    /// The commit is a network request: the system is asked to keep the process running until it is answered.
    private static func flushInBackground(_ window: UndoWindow) {
        guard window.hasPendingWork else { return }
        let application = UIApplication.shared
        let task = application.beginBackgroundTask(withName: "undo-window-flush")
        Task {
            await window.flush()
            if task != .invalid { application.endBackgroundTask(task) }
        }
    }
}

extension View {
    /// Shows the open change of `window` as "message · Undo" at the bottom, and sends it when the app goes to the
    /// background or this screen disappears. `sideClearance` keeps the toast clear of a floating button.
    /// With `trailingClearance` the toast is leading-aligned and keeps that distance from the trailing edge (Chats: the 56pt
    /// new-chat button, 20pt in, plus a gap); `bottomInset` centres it on that button.
    func undoToast(
        _ window: UndoWindow,
        sideClearance: CGFloat = Theme.Spacing.l,
        trailingClearance: CGFloat? = nil,
        bottomInset: CGFloat = Theme.Spacing.s
    ) -> some View {
        modifier(UndoToastModifier(
            window: window, sideClearance: sideClearance, trailingClearance: trailingClearance, bottomInset: bottomInset
        ))
    }
}
