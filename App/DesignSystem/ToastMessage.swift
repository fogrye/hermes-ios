import Foundation

/// A transient message shown by `.toast(_:)`.
struct ToastMessage: Identifiable, Equatable {
    enum Style: Equatable {
        case info
        case error
    }

    let id = UUID()
    var text: String
    var style: Style = .info

    static func error(_ text: String) -> ToastMessage { ToastMessage(text: text, style: .error) }
    static func info(_ text: String) -> ToastMessage { ToastMessage(text: text, style: .info) }
}
