import Foundation
import SwiftUI
import Testing
import HermesMarkdown
@testable import HermesMarkdownUI

@MainActor
private func renderedSize<V: View>(_ view: V, width: CGFloat = 390) -> CGSize? {
    let renderer = ImageRenderer(content: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
    renderer.scale = 1
    guard let image = renderer.cgImage else { return nil }
    return CGSize(width: image.width, height: image.height)
}

/// Answers every preview with a 40 pt box and remembers what it was asked.
@MainActor
private final class RecordingProvider: MarkdownMediaProviding {
    var previews: [(file: String, pageHeight: CGFloat, isStreaming: Bool)] = []

    func mediaView(forPath path: String) -> AnyView { AnyView(EmptyView()) }

    func previewView(forFile file: String, pageHeight: CGFloat, isStreaming: Bool) -> AnyView {
        previews.append((file, pageHeight, isStreaming))
        return AnyView(Color.red.frame(height: 40))
    }
}

/// What a `::preview` block is drawn as (`DirectiveBlockView`) and the size of its card.
@Suite("Preview directive rendering")
@MainActor
struct PreviewDirectiveRenderTests {
    private func complete(_ file: String = "/tmp/a.html", height: String? = nil) -> MarkdownDirective {
        MarkdownDirective(
            name: "preview", attributes: ["file": file].merging(height.map { ["height": $0] } ?? [:]) { $1 },
            source: "::preview{file=\"\(file)\"}"
        )
    }

    private func open(_ source: String = "::preview{file=\"/tmp/a.ht") -> MarkdownDirective {
        MarkdownDirective(name: "preview", attributes: [:], source: source, isOpen: true)
    }

    private func block(_ directive: MarkdownDirective, provider: RecordingProvider?, streaming: Bool) -> some View {
        DirectiveBlockView(directive: directive, style: .message)
            .environment(\.markdownMedia, provider)
            .environment(\.markdownIsStreaming, streaming)
    }

    @Test("a complete preview goes to the host's provider with the file and the page height")
    func goesToTheProvider() throws {
        let provider = RecordingProvider()
        let size = try #require(renderedSize(block(complete(height: "300"), provider: provider, streaming: false)))
        #expect(size.height == 40)
        #expect(provider.previews.last?.file == "/tmp/a.html")
        #expect(provider.previews.last?.pageHeight == 300)
        #expect(provider.previews.last?.isStreaming == false)
    }

    @Test("the page height: the attribute held to Desktop's band, 280 without, never past the phone cap")
    func pageHeight() {
        #expect(PreviewDirective.inlineHeight(fromAttribute: nil) == 280)
        #expect(PreviewDirective.inlineHeight(fromAttribute: "300") == 300)
        #expect(PreviewDirective.inlineHeight(fromAttribute: "50") == 120)
        #expect(PreviewDirective.inlineHeight(fromAttribute: "900") == CGFloat(PreviewDirective.maxInlineHeight))
        #expect(PreviewDirective.inlineHeight(fromAttribute: "wide") == 280)
    }

    @Test("on its side a phone caps the page so the whole card, its header included, fits above the composer")
    func landscapeCap() {
        let header = CanvasCard.baseHeaderHeight
        for window in [CGFloat(375), 390, 402, 440] {
            let page = DirectiveBlockView.cappedPageHeight(designed: 280, windowHeight: window, headerHeight: header)
            #expect(page < 280, "a card of 280 + header does not fit a window \(window) pt tall")
            #expect(page >= CGFloat(PreviewDirective.minHeight) / 2)
        }
        // A tall enough window keeps the design; a tiny one keeps a usable page.
        #expect(DirectiveBlockView.cappedPageHeight(designed: 280, windowHeight: 874, headerHeight: header) == 280)
        #expect(DirectiveBlockView.cappedPageHeight(designed: 280, windowHeight: 100, headerHeight: header) == 60)
        // A bigger header (larger text) takes its share.
        let larger = DirectiveBlockView.cappedPageHeight(designed: 280, windowHeight: 440, headerHeight: 80)
        #expect(larger < DirectiveBlockView.cappedPageHeight(designed: 280, windowHeight: 440, headerHeight: header))
    }

    @Test("while the reply streams, a preview is asked for as streaming")
    func streamingFlag() {
        let provider = RecordingProvider()
        _ = renderedSize(block(complete(), provider: provider, streaming: true))
        #expect(provider.previews.last?.isStreaming == true)
    }

    @Test("an open directive shows nothing while the reply streams, and is never given to the provider")
    func openIsHeldBack() throws {
        let provider = RecordingProvider()
        for source in ["::", "::pre", "::preview{", "::preview{file=\"/tmp/a.ht"] {
            let size = renderedSize(block(open(source), provider: provider, streaming: true))
            #expect(size == nil || size?.height == 0, "\(source): \(String(describing: size))")
        }
        #expect(provider.previews.isEmpty)
    }

    @Test("an open directive of a settled text is shown as written")
    func openSettled() throws {
        let provider = RecordingProvider()
        let size = try #require(renderedSize(block(open("::preview{file=\"/tmp/a.ht"), provider: provider, streaming: false)))
        #expect(size.height > 0)
        #expect(provider.previews.isEmpty)
    }

    @Test("with no host provider the file's name stands in, at one line")
    func withoutProvider() throws {
        let size = try #require(renderedSize(block(complete(), provider: nil, streaming: false)))
        #expect(size.height > 0 && size.height < 40)
    }

    @Test("the card is one size in every phase: waiting, loading, failed and with the page")
    func cardSizeNeverChanges() throws {
        for height in [CGFloat(120), 280, 480] {
            let phases: [HostedPage.Phase] = [
                .waiting, .loading, .unavailable("Couldn't read chart.html."), .page("<html><title>Chart</title></html>"),
            ]
            let sizes = try phases.map { phase in
                try #require(renderedSize(
                    PreviewPageCard(page: HostedPage(fileName: "chart.html", phase: phase, height: height, open: {}))
                )).height
            }
            #expect(Set(sizes).count == 1, "\(height): \(sizes)")
            #expect(sizes.first == CanvasCard.baseHeaderHeight + height)
        }
    }
}
