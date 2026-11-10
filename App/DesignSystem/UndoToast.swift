import SwiftUI

/// "Chat deleted · Undo": a glass capsule at the bottom of a list screen for the length of an `UndoWindow`.
struct UndoToast: View {
    let message: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Text(message)
                .font(.subheadline.weight(.medium))
                .fadeTruncation()
                .lineLimit(1)
            Button("Undo", action: undo)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("undo.toast.undo")
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undo.toast")
    }
}

private struct UndoToastModifier: ViewModifier {
    let window: UndoWindow
    /// Space kept free on each side (a floating button that shares the bottom edge).
    let sideClearance: CGFloat

    func body(content: Content) -> some View {
        content
            // An overlay: the list underneath keeps its size and position while the toast comes and goes.
            .overlay(alignment: .bottom) {
                if let notice = window.notice {
                    UndoToast(message: notice.message) { window.undo(notice.id) }
                        .id(notice.id)
                        .padding(.horizontal, sideClearance)
                        .padding(.bottom, Theme.Spacing.s)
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
    func undoToast(_ window: UndoWindow, sideClearance: CGFloat = Theme.Spacing.l) -> some View {
        modifier(UndoToastModifier(window: window, sideClearance: sideClearance))
    }
}
