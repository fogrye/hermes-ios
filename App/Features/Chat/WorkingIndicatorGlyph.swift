import SwiftUI

/// The working indicator: one glyph of the chosen style, changing in place. It is drawn into a slot as wide as the widest
/// frame of its style (every frame is laid out invisibly, the current one on top), so neither a row nor the text beside it
/// changes size when the frame does. Which frame shows is a function of the time alone (`WorkingIndicatorStyle.frame(at:)`),
/// so there is no state, and with Reduce Motion the first frame stands still. "Off" draws nothing and takes no room.
struct WorkingIndicatorGlyph: View {
    let style: WorkingIndicatorStyle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !style.frames.isEmpty {
            ZStack(alignment: .leading) {
                ForEach(style.frames, id: \.self) { frame in
                    Text(frame).hidden()
                }
                glyph
            }
            .lineLimit(1)
            .fixedSize()
            .accessibilityHidden(true)
            .accessibilityIdentifier("chat.status.indicator")
        }
    }

    @ViewBuilder
    private var glyph: some View {
        if reduceMotion {
            Text(style.frames[0])
        } else {
            TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: style.interval)) { context in
                Text(style.frame(at: context.date))
            }
        }
    }
}
