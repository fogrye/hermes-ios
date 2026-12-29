import SwiftUI

/// The Watch palette (design boards). Compiled into the Watch app and the Watch widget extension.
enum WatchTheme {
    static let amber = Color(hex: "#FFBF1F")
    /// Glyphs and text on amber.
    static let onAmber = Color(hex: "#1A1300")
    /// Solid row and card background.
    static let cell = Color(hex: "#1C1C1F")
    /// The Deny button.
    static let deny = Color(hex: "#2C2C30")
    static let text = Color(hex: "#F2F2F3")
    static let secondary = Color(hex: "#A3A3AB")
    static let tertiary = Color(hex: "#8B8B93")
    static let red = Color(hex: "#F2665A")
    static let blue = Color(hex: "#5B8CFF")
    static let lightBlue = Color(hex: "#8FB0FF")
    static let yellow = Color(hex: "#FFD60A")
}

extension Color {
    /// `#RRGGBB` (or `RRGGBB`); anything else gives a neutral grey.
    init(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else {
            self = Color(white: 0.5)
            return
        }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255
        )
    }
}
