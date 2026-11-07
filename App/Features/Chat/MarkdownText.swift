import HermesMarkdownUI
import SwiftUI

/// The single place the transcript renders Markdown. Settled text is selectable in place (a long press starts the system
/// selection, with Copy / Share / Look Up); text that is still streaming is not (it changes under the selection).
struct MarkdownText: View, Equatable {
    enum Style {
        case message
        case reasoning
    }

    let text: String
    var style: Style = .message
    /// The text is still receiving deltas (the parse is not cached process-wide).
    var isStreaming = false

    var body: some View {
        MarkdownView(text, style: style == .reasoning ? .reasoning : .message, isStreaming: isStreaming, selectable: !isStreaming)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
