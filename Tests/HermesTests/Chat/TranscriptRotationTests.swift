import Testing
import UIKit

@testable import Hermes

/// Turning the phone: the transcript keeps the reader's place and measures its rows again at the new width (part of the
/// transcript collection suite).
extension TranscriptControllerTests {
    /// The insets of the bars in landscape (a compact navigation bar, no status bar, the composer, the home indicator).
    private static let landscapeInsets = UIEdgeInsets(top: 52, left: 0, bottom: 96, right: 0)

    private static let landscapeFrame = CGRect(x: 0, y: 0, width: 874, height: 402)
    private static let portraitFrame = CGRect(x: 0, y: 0, width: 402, height: 874)

    /// The row at the top of what the reader sees: its id, where its top is under that edge and its height.
    typealias Reader = (id: String, placed: CGFloat, height: CGFloat)

    private static func reader(_ host: Host) throws -> Reader {
        let visibleTop = host.collection.contentOffset.y + host.collection.adjustedContentInset.top
        let index = try #require(host.controller.layout.firstIndex(reaching: visibleTop))
        let frame = try #require(host.controller.layout.frame(of: "m#\(index)"))
        return ("m#\(index)", frame.minY - visibleTop, frame.height)
    }

    /// Where the row's top is under the top of what the reader sees now, and its height.
    private static func place(of id: String, in host: Host) throws -> (placed: CGFloat, height: CGFloat) {
        let frame = try #require(host.controller.layout.frame(of: id))
        let top = host.collection.contentOffset.y + host.collection.adjustedContentInset.top
        return (frame.minY - top, frame.height)
    }

    /// Turns the phone: the window takes the other shape and the screen reports the bars it has there (`barsFirst`: the
    /// bars arrive in a layout pass of their own, before the pass that has the new width; SwiftUI reports them before, in or
    /// after it). Returns the row the reader had at the top of the screen when the width changed.
    @discardableResult
    private static func rotate(_ host: Host, landscape: Bool, barsFirst: Bool = false) async throws -> Reader {
        let bars = landscape ? landscapeInsets : insets
        if barsFirst {
            host.input.insets = bars
            host.push()
            await host.settle()
        }
        let anchor = try reader(host)
        host.window?.frame = landscape ? landscapeFrame : portraitFrame
        if !barsFirst {
            host.input.insets = bars
            host.push()
        }
        host.window?.layoutIfNeeded()
        return anchor
    }

    @Test(
        "a rotation keeps the row at the top of the screen where the reader had it, and the heights are measured again",
        arguments: [false, true]
    )
    func rotationKeepsTheAnchor(barsFirst: Bool) async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        host.drag(by: -2500)
        await host.settle()
        let portraitWidth = host.controller.layout.itemWidth

        let before = try await Self.rotate(host, landscape: true, barsFirst: barsFirst)
        await host.settle()
        #expect(host.controller.layout.itemWidth > portraitWidth + 100, "the layout still measures at the portrait width")
        let after = try Self.place(of: before.id, in: host)
        #expect(after.height < before.height - 5, "the row was not measured again at the wider width")
        let wanted = TranscriptRestore.place(saved: before.placed, savedHeight: before.height, height: after.height)
        #expect(abs(after.placed - wanted) < 1, "the anchor row moved from \(before.placed) to \(after.placed)")
        #expect(!host.state.isFollowing)

        // Back to portrait once the hold is over: the row that is at the top then is at its place again.
        try? await Task.sleep(for: TranscriptViewController.rotationHold + .milliseconds(300))
        let landscape = try await Self.rotate(host, landscape: false, barsFirst: barsFirst)
        await host.settle()
        let back = try Self.place(of: landscape.id, in: host)
        let backWanted = TranscriptRestore.place(saved: landscape.placed, savedHeight: landscape.height, height: back.height)
        #expect(abs(back.placed - backWanted) < 1, "back in portrait the row moved from \(landscape.placed) to \(back.placed)")
        host.close()
    }

    @Test("turning there and back within a second puts the reader at the place they started from")
    func rotationThereAndBack() async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        host.drag(by: -2500)
        await host.settle()
        let start = try Self.reader(host)
        try await Self.rotate(host, landscape: true)
        host.window?.layoutIfNeeded()
        try await Self.rotate(host, landscape: false)
        await host.settle()
        let end = try Self.place(of: start.id, in: host)
        #expect(abs(end.placed - start.placed) < 1, "the row started at \(start.placed) and came back to \(end.placed)")
        host.close()
    }

    @Test("a rotation keeps the end of a transcript that follows it, and keeps following")
    func rotationKeepsTheEnd() async throws {
        let host = try Host(items: Self.blocks(0..<300))
        await host.settle()
        #expect(host.state.isFollowing)
        try await Self.rotate(host, landscape: true)
        await host.settle()
        #expect(abs(host.distance) < 1, "landscape: \(host.distance) pt short of the end")
        #expect(host.state.isFollowing)
        try await Self.rotate(host, landscape: false)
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
        try await Self.rotate(host, landscape: true)
        host.window?.layoutIfNeeded()
        host.drag(by: -600)
        await host.settle()
        let offset = host.collection.contentOffset.y
        host.window?.layoutIfNeeded()
        #expect(abs(host.collection.contentOffset.y - offset) < 0.5)
        host.close()
    }
}
