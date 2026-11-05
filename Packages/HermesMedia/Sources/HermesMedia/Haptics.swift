#if canImport(UIKit)
import UIKit
#endif

/// Feedback taps. Real on iOS; no-ops elsewhere.
@MainActor
public enum Haptics {
    public static func send() { impact(.light) }
    public static func recordStart() { impact(.medium) }
    public static func recordStop() { impact(.soft) }
    public static func success() { notify(.success) }
    public static func warning() { notify(.warning) }

    public static func selection() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    #if os(iOS)
    private static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    private static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
    #else
    private enum Style { case light, medium, soft }
    private enum Notification { case success, warning }
    private static func impact(_ style: Style) {}
    private static func notify(_ type: Notification) {}
    #endif
}
