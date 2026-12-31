import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The block that ends a streaming reply draws a cursor; the row must not change its height when the reply finishes.
@MainActor
@Suite("Assistant block row")
struct AssistantBlockRowTests {
    nonisolated private static let sentence = "The migration finished without errors, the tests pass and the follow-up work is listed."

    @Test(
        "the last block is as tall while it streams, with the cursor, as when it is finished",
        arguments: [sentence, "## \(sentence)", "- one\n- two\n- \(sentence)"]
    )
    func streamingCursorTakesNoRoom(markdown: String) throws {
        let block = try #require(MarkdownParser.parse(markdown).first)
        func host(isStreaming: Bool, isLast: Bool = true) -> UIHostingController<AssistantBlockRow> {
            UIHostingController(
                rootView: AssistantBlockRow(block: block, messageID: "m", isStreaming: isStreaming, isLast: isLast)
            )
        }
        let streaming = host(isStreaming: true)
        let finished = host(isStreaming: false)
        // Many widths: at some of them the last line is full, where anything the cursor laid out would wrap.
        for width in stride(from: CGFloat(200), through: 400, by: 4) {
            let room = CGSize(width: width, height: .greatestFiniteMagnitude)
            #expect(streaming.sizeThatFits(in: room).height == finished.sizeThatFits(in: room).height, "at width \(width)")
        }
        // The heights compared are those of a row that does draw the cursor: of two streaming rows, only the last one does.
        #expect(try picture(streaming) != picture(host(isStreaming: true, isLast: false)), "the streaming row drew no cursor")
    }

    private func picture(_ host: UIHostingController<AssistantBlockRow>) throws -> Data {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 370, height: 400)
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }
}
