import SwiftUI

/// The 26pt waveform row: 14 bars, 3pt wide, 4pt apart.
struct Waveform: View {
    enum Style { case listening, speaking, muted }

    var style: Style
    var levels: [Double]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<14, id: \.self) { index in
                let level = index < levels.count ? min(max(levels[index], 0), 1) : 0
                switch style {
                case .muted:
                    Circle().fill(Color(hex: "4A4A50")).frame(width: 3, height: 3)
                case .listening, .speaking:
                    Capsule()
                        .fill(style == .speaking ? WatchTheme.blue : Color.white)
                        .frame(width: 3, height: max(3, 26 * level))
                }
            }
        }
        .frame(height: 26)
        .animation(.easeOut(duration: 0.12), value: levels)
        .accessibilityHidden(true)
    }
}
