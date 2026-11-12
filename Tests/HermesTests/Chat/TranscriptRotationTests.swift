import Testing
import UIKit

@testable import Hermes

/// Turning the phone: the transcript keeps the reader's place and measures its rows again at the new width (part of the
/// transcript collection suite).
extension TranscriptControllerTests {
    /// The insets of the bars in landscape (a compact navigation bar, no status bar, the composer, the home indicator).
    private static let landscapeInsets = UIEdgeInsets(top: 52, left: 0, bottom: 96, right: 0)

    /// Turns the phone: the window takes the other shape and the screen reports the bars it has there.
    private static func rotate(_ host: Host, landscape: Bool) {
        host.window?.frame = landscape ? CGRect(x: 0, y: 0, width: 874, height: 402) : CGRect(x: 0, y: 0, width: 402, height: 874)
        host.input.insets = landscape ? landscapeInsets : insets
        host.push()
        host.window?.layoutIfNeeded()
    }

    @Test("a rotation keeps the row at the top of the screen where the reader had it, and the heights are measured again")
    func rotationKeepsTheAnchor() async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        host.drag(by: -2500)
        await host.settle()
        let layout = host.controller.layout
        let portraitWidth = layout.itemWidth
        let visibleTop = host.collection.contentOffset.y + host.collection.adjustedContentInset.top
        let index = try #require(layout.firstIndex(reaching: visibleTop))
        let id = "m#\(index)"
        let before = try #require(layout.frame(of: id))
        let placed = before.minY - visibleTop

        Self.rotate(host, landscape: true)
        await host.settle()
        #expect(layout.itemWidth > portraitWidth + 100, "the layout still measures at the portrait width")
        let after = try #require(layout.frame(of: id))
        #expect(after.height < before.height - 5, "the row was not measured again at the wider width")
        let top = host.collection.contentOffset.y + host.collection.adjustedContentInset.top
        let wanted = TranscriptRestore.place(saved: placed, savedHeight: nil, height: after.height)
        #expect(abs(after.minY - top - wanted) < 1, "the anchor row moved from \(placed) to \(after.minY - top)")
        #expect(!host.state.isFollowing)

        // Back to portrait: the same row is at its place again, with the height it had.
        Self.rotate(host, landscape: false)
        await host.settle()
        let back = try #require(layout.frame(of: id))
        #expect(abs(back.height - before.height) < 0.5, "the portrait height was not measured again (\(back.height) vs \(before.height))")
        host.close()
    }

    @Test("a rotation keeps the end of a transcript that follows it, and keeps following")
    func rotationKeepsTheEnd() async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        #expect(host.state.isFollowing)
        Self.rotate(host, landscape: true)
        await host.settle()
        #expect(abs(host.distance) < 1, "landscape: \(host.distance) pt short of the end")
        #expect(host.state.isFollowing)
        Self.rotate(host, landscape: false)
        await host.settle()
        #expect(abs(host.distance) < 1, "portrait again: \(host.distance) pt short of the end")
        #expect(host.state.isFollowing)
        host.close()
    }

    @Test("the reader who scrolls right after a rotation is not pulled back to the held row")
    func rotationHoldEndsWithTheReadersScroll() async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        host.drag(by: -2500)
        await host.settle()
        Self.rotate(host, landscape: true)
        host.window?.layoutIfNeeded()
        host.drag(by: -600)
        await host.settle()
        let offset = host.collection.contentOffset.y
        host.window?.layoutIfNeeded()
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5)
        host.close()
    }
}
