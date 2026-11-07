import SwiftUI

struct ToastBanner: View {
    var message: ToastMessage

    var body: some View {
        Label(message.text, systemImage: message.style == .error ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(message.style == .error ? Color.red : Color.primary)
            .labelStyle(.titleAndIcon)
            .fadeTruncation()
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("toast")
    }
}

private struct ToastModifier: ViewModifier {
    @Binding var message: ToastMessage?
    var duration: Duration

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let message {
                    ToastBanner(message: message)
                        .padding(.top, Theme.Spacing.s)
                        .padding(.horizontal, Theme.Spacing.l)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onAppear { AccessibilityNotification.Announcement(message.text).post() }
                        .onTapGesture { self.message = nil }
                }
            }
            .animation(.snappy, value: message)
            .task(id: message?.id) {
                guard message != nil else { return }
                try? await Task.sleep(for: duration)
                if !Task.isCancelled { message = nil }
            }
    }
}

extension View {
    /// Shows `message` as a glass capsule at the top for a few seconds, then clears the binding.
    func toast(_ message: Binding<ToastMessage?>, duration: Duration = .seconds(3.5)) -> some View {
        modifier(ToastModifier(message: message, duration: duration))
    }
}

#Preview {
    @Previewable @State var message: ToastMessage? = .error("Rename failed")
    Color.clear.toast($message)
}
