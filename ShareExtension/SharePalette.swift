import SwiftUI
import UIKit

/// The Graphite & Signal colours for the extension (it does not compile `Theme.swift` and has no AccentColor asset, so
/// `.accentColor` would be system blue). Same values as `Theme`.
enum SharePalette {
    static let signal = dynamic(light: 0xE5A000, dark: 0xFFBF1F)
    static let signalInk = dynamic(light: 0x8A5A00, dark: 0xFFC94D)
    static let ink = Color(.label)
    static let ink2 = dynamic(light: 0x55555C, dark: 0xA3A3AB)
    static let ink3 = dynamic(light: 0x6E6E75, dark: 0x8B8B93)
    static let ground = dynamic(light: 0xFAFAF9, dark: 0x0B0B0C)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x151517)
    static let fill = dynamic(light: 0xF1F1EF, dark: 0x232327)
    static let hairline = dynamic(light: 0xE6E6E3, dark: 0x2A2A2F)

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

/// Send: amber capsule, dark label.
struct SignalButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.black.opacity(isEnabled ? 0.88 : 0.4))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(SharePalette.signal.opacity(isEnabled ? 1 : 0.4), in: .capsule)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Secondary: quiet fill, ink label.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(SharePalette.ink.opacity(isEnabled ? 1 : 0.4))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(SharePalette.fill, in: .capsule)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}
