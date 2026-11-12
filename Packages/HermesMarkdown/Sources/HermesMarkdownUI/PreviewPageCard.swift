import HermesMarkdown
import SwiftUI

/// An HTML file of the Hermes host that a reply draws in place (`::preview{file="chart.html"}`), as far as the app knows it.
public struct HostedPage {
    public enum Phase: Equatable, Sendable {
        /// The reply is still being written; Desktop reads the file only once it has settled (a file that is still being
        /// written would draw as garbage).
        case waiting
        /// The file is being read.
        case loading
        /// The page's text.
        case page(String)
        /// The file could not be shown; the message says why.
        case unavailable(String)
    }

    public var fileName: String
    public var phase: Phase
    /// The height of the page area (the card is this and its header tall), the same in every phase.
    public var height: CGFloat
    /// What Open and a tap on the page do (the host's file viewer).
    public var open: () -> Void

    public init(fileName: String, phase: Phase, height: CGFloat, open: @escaping () -> Void) {
        self.fileName = fileName
        self.phase = phase
        self.height = height
        self.open = open
    }

    var page: String? {
        if case let .page(text) = phase { text } else { nil }
    }
}

/// The card a `::preview` of an HTML file is drawn as: the canvas card of an `html` block (title, a live page in a fixed box,
/// Open, the page's options with the network switch), whose page comes from a file of the host. Its box is one size in every
/// phase, so the page arriving replaces the stand-in without moving anything.
public struct PreviewPageCard: View {
    private let page: HostedPage
    private let style: MarkdownStyle

    public init(page: HostedPage, style: MarkdownStyle = .message) {
        self.page = page
        self.style = style
    }

    public var body: some View {
        CanvasCard(hosted: page, style: style)
    }
}

extension PreviewDirective {
    /// The page area's height in a reply (Desktop sizes the frame to its content and uses `height` only to start; a card
    /// here never changes size once drawn, so it is this): the attribute, or Desktop's 280, never more than a phone screen
    /// has room for (the viewer shows the page in full).
    public static let maxInlineHeight = 480

    public static func inlineHeight(fromAttribute raw: String?) -> CGFloat {
        CGFloat(min(maxInlineHeight, height(fromAttribute: raw) ?? defaultHeight))
    }
}
