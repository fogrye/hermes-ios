import SwiftUI
import UIKit

/// Graphite & Signal colours for the Live Activity (the widget target does not compile `Theme.swift` and has no AccentColor
/// asset). Same values as `Theme`.
enum WidgetPalette {
    static let signal = dynamic(light: 0xE5A000, dark: 0xFFBF1F)
    static let ink2 = dynamic(light: 0x55555C, dark: 0xA3A3AB)
    static let ink3 = dynamic(light: 0x6E6E75, dark: 0x8B8B93)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x151517)
    static let fill = dynamic(light: 0xF1F1EF, dark: 0x232327)
    static let working = dynamic(light: 0x2563EB, dark: 0x5B8CFF)
    static let needsInput = Color(red: 1, green: 0.839, blue: 0.039)

    nonisolated private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1
            )
        })
    }
}
