import HermesMarkdown
import SwiftUI

/// A diff as lines with full-width backgrounds: green for added, red for removed, a quiet purple for headers and hunk
/// markers. The width of every line is the block's or the widest line's, whichever is more, so the bands are even bars, not
/// ragged text backgrounds (`FadingHorizontalScroll(fillsWidth:)` gives it at least the block's width).
struct DiffBodyView: View, Equatable {
    let code: String
    let style: MarkdownStyle

    var body: some View {
        let lines = DiffParser.lines(code)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                Text(line.text.isEmpty ? " " : line.text)
                    .font(style.codeFont)
                    .foregroundStyle(Self.foreground(for: line.kind))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Self.background(for: line.kind))
                    .accessibilityLabel(Self.spoken(line))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    static func background(for kind: CodeToken.Kind) -> Color {
        switch kind {
        case .inserted: Color.green.opacity(0.2)
        case .deleted: Color.red.opacity(0.2)
        case .meta: Color.purple.opacity(0.1)
        default: .clear
        }
    }

    static func foreground(for kind: CodeToken.Kind) -> Color {
        switch kind {
        case .meta: .purple
        case .inserted, .deleted: .primary
        default: .primary.opacity(0.85)
        }
    }

    private static func spoken(_ line: DiffLine) -> String {
        switch line.kind {
        case .inserted: "Added: \(line.text)"
        case .deleted: "Removed: \(line.text)"
        default: line.text
        }
    }
}
