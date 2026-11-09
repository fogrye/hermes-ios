import HermesMarkdown
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The transcript's collection view controller, hosted in a real window: it opens at the end on the first layout, an update
/// touches only the cells whose item changed, following the end and the reading position behave as `ChatFollowRule` says,
/// and the controller is freed with its screen.
@MainActor
@Suite("Transcript collection", .serialized)
struct TranscriptControllerTests {
    private static let insets = UIEdgeInsets(top: 116, left: 0, bottom: 134, right: 0)

    @MainActor
    private final class Host {
        let state = TranscriptScrollState()
        let controller: TranscriptViewController
        var window: UIWindow?
        var configured: [String] = []
        var input: TranscriptInput

        init(items: [TranscriptCellItem]) throws {
            controller = TranscriptViewController(state: state, actions: Self.actions(), pixel: 1.0 / 3)
            input = TranscriptInput(
                items: items, hasEarlier: false, sendCount: 0, newestUserID: nil, newestRequestRowID: nil, sideCardCount: 0,
                jump: nil, insets: TranscriptControllerTests.insets,
                environment: TranscriptEnvironment(
                    openURL: OpenURLAction { _ in .discarded }, showToast: ShowToastAction(), markdownMedia: nil,
                    markdownFiles: nil, chatFiles: nil, canvasResolver: nil
                )
            )
            controller.cellConfigured = { [weak self] in self?.configured.append($0) }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            self.window = window
            controller.update(input, actions: Self.actions(), toggleTurn: { _ in })
            window.rootViewController = controller
            window.makeKeyAndVisible()
        }

        static func actions() -> ChatRowActions {
            ChatRowActions(
                toggle: { _ in }, openAttachment: { _, _ in }, retryMessage: { _ in }, retryTurn: {}, editMessage: { _ in },
                regenerate: { _ in }, answerApproval: { _, _ in }, dismissSide: { _ in }, branchTurn: { _ in },
                showArtifacts: { _ in }, retrySide: { _ in }, answerClarify: { _, _ in },
                images: MediaImageLoader(dashboard: FakeDashboard())
            )
        }

        func update(_ items: [TranscriptCellItem]) {
            input.items = items
            controller.update(input, actions: Self.actions(), toggleTurn: { _ in })
        }

        var collection: UICollectionView { controller.collectionView }

        /// How far content still extends below the visible bottom edge.
        var distance: CGFloat {
            collection.contentSize.height + collection.adjustedContentInset.bottom
                - (collection.contentOffset.y + collection.bounds.height)
        }

        func settle() async {
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(40))
                window?.layoutIfNeeded()
            }
        }

        func close() {
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
        }
    }

    private static func block(_ index: Int, text: String? = nil) -> TranscriptCellItem {
        let text = text ?? "Paragraph \(index). The migration finished without errors, the tests pass and the follow-up work is listed in the pull request description."
        return TranscriptCellItem(
            id: "m#\(index)", gap: 10,
            content: .block(
                messageID: "m", block: MarkdownParser.parse(text).first, isStreaming: false, isLast: false, fadesIn: false
            )
        )
    }

    private static func blocks(_ range: Range<Int>) -> [TranscriptCellItem] { range.map { block($0) } }

    @Test("a long chat opens at its end on the first layout, with no jump button")
    func opensAtTheEnd() async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        #expect(abs(host.distance) < 1, "the view starts \(host.distance) pt short of the end")
        #expect(host.collection.contentOffset.y > 1000)
        #expect(host.state.isFollowing)
        #expect(!host.state.hasContentBelow)
        // Only what is on screen has a cell: nowhere near 300 were made.
        #expect(host.configured.count < 40, "\(host.configured.count) cells were made for the first frame")
        host.close()
    }

    @Test("a short chat sits at the bottom of the viewport")
    func shortChatIsBottomAligned() async throws {
        let host = try Host(items: Self.blocks(0..<2))
        await host.settle()
        let layout = host.controller.layout
        let last = try #require(layout.frame(of: "m#1"))
        let visibleBottom = host.collection.contentOffset.y + host.collection.bounds.height
            - host.collection.adjustedContentInset.bottom
        #expect(abs(last.maxY + TranscriptViewController.endMargin - visibleBottom) < 1)
        #expect(host.collection.contentOffset.y == -host.collection.adjustedContentInset.top)
        host.close()
    }

    @Test("a streamed batch reconfigures only the item that changed and keeps following the end")
    func streamingTouchesOnlyTheTail() async throws {
        let host = try Host(items: Self.blocks(0..<120))
        await host.settle()
        host.configured.removeAll()
        var items = Self.blocks(0..<120)
        items[119] = Self.block(119, text: String(repeating: "A much longer tail paragraph that wraps. ", count: 12))
        host.update(items)
        await host.settle()
        #expect(host.configured == ["m#119"], "reconfigured: \(host.configured)")
        #expect(abs(host.distance) < 1, "still following the end")

        host.configured.removeAll()
        items.append(Self.block(120))
        host.update(items)
        await host.settle()
        #expect(abs(host.distance) < 1)
        #expect(!host.configured.contains("m#0"))
        host.close()
    }

    @Test("a reader who scrolled away is not moved by streaming below, and the jump button offers the end")
    func readerStays() async throws {
        let host = try Host(items: Self.blocks(0..<200))
        await host.settle()
        host.controller.scrollViewWillBeginDragging(host.collection)
        #expect(!host.state.isFollowing)
        host.collection.contentOffset.y -= 3000
        await host.settle()
        let offset = host.collection.contentOffset.y
        var items = Self.blocks(0..<200)
        items[199] = Self.block(199, text: String(repeating: "More text arriving below. ", count: 30))
        items.append(Self.block(200))
        host.update(items)
        await host.settle()
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5, "streaming moved the reading position")
        #expect(host.state.hasContentBelow)
        host.close()
    }

    @Test("older rows prepended above keep the item the reader sees at the same screen y")
    func prependKeepsThePlace() async throws {
        let host = try Host(items: Self.blocks(100..<300))
        await host.settle()
        host.controller.scrollViewWillBeginDragging(host.collection)
        host.collection.contentOffset.y -= 2500
        await host.settle()
        let layout = host.controller.layout
        let visibleTop = host.collection.contentOffset.y + host.collection.adjustedContentInset.top
        let index = try #require(layout.firstIndex(reaching: visibleTop))
        let id = "m#\(100 + index)"
        let before = try #require(layout.frame(of: id)).minY - host.collection.contentOffset.y
        host.update(Self.blocks(60..<300))
        await host.settle()
        let after = try #require(layout.frame(of: id)).minY - host.collection.contentOffset.y
        #expect(abs(after - before) < 0.5, "the item moved from y=\(before) to y=\(after)")
        host.close()
    }

    @Test("the controller and its cells are freed with their screen")
    func controllerIsFreed() async throws {
        weak var weakController: TranscriptViewController?
        var host: Host? = try Host(items: Self.blocks(0..<40))
        weakController = host?.controller
        await host?.settle()
        host?.close()
        host = nil
        for _ in 0..<20 { await drainMainActor() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(weakController == nil, "the transcript controller outlived its screen")
    }
}
