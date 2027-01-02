import HermesCore
import HermesMarkdown
import SwiftUI
import Testing
import UIKit
@testable import Hermes

/// One tap of the jump button ends at the real end of the content, also when the rows on the way are much taller (or
/// shorter) than their estimates, and it gets there in one motion.
@MainActor
@Suite("Transcript jump to the end", .serialized)
struct TranscriptJumpTests {
    private final class Recorder: NSObject {
        private var link: CADisplayLink?
        private let read: () -> (CGFloat, CGFloat)
        private(set) var samples: [(offset: CGFloat, distance: CGFloat)] = []

        init(read: @escaping () -> (CGFloat, CGFloat)) {
            self.read = read
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick() { samples.append(read()) }

        func stop() { link?.invalidate() }
    }

    /// Short rows at both ends, which is all that is measured when the button is tapped; tall ones between.
    private static func rows(middle: String) -> [TranscriptCellItem] {
        (0..<120).map { index in
            TranscriptControllerTests.block(index, text: (25..<95).contains(index) ? middle : nil)
        }
    }

    @Test(arguments: [
        String(repeating: "A much longer paragraph that wraps over many lines. ", count: 14),
        "x",
    ])
    func oneTapEndsAtTheEndInOneMotion(middle: String) async throws {
        let host = try await Self.readerAtTheTop(middle: middle)
        let recorder = Recorder { (host.collection.contentOffset.y, host.distance) }
        host.state.jumpToBottom()
        #expect(await host.wait { abs(host.distance) < 1 })
        try await Task.sleep(for: .seconds(1))
        recorder.stop()
        let offsets = recorder.samples.map(\.offset)
        let steps = zip(offsets.dropFirst(), offsets).map { $0 - $1 }
        #expect(abs(host.distance) < 1, "ended \(host.distance) pt short")
        // Forward only, and into the end slowly: the last step is a small one, not a jump over what the aim fell short of.
        #expect(steps.allSatisfy { $0 > -1 }, "the view went back: \(steps.filter { $0 <= -1 })")
        let moving = steps.filter { abs($0) > 0.5 }
        #expect(moving.count > 5, "no motion: \(moving)")
        #expect((moving.last ?? 0) < 60, "the view arrived with a jump of \(moving.last ?? 0) pt: \(moving.suffix(4))")
        host.close()
    }

    @Test func withReduceMotionTheViewIsAtTheEndAtOnce() async throws {
        let host = try await Self.readerAtTheTop(middle: "x")
        host.controller.reducesMotion = { true }
        host.state.jumpToBottom()
        host.window?.layoutIfNeeded()
        #expect(abs(host.distance) < 1, "\(host.distance) pt short")
        host.close()
    }

    @Test func aFingerTakesTheViewOverOnTheWay() async throws {
        let host = try await Self.readerAtTheTop(middle: "x")
        host.state.jumpToBottom()
        let start = host.collection.contentOffset.y
        #expect(await host.wait { host.collection.contentOffset.y > start + 100 })
        host.drag(by: -50)
        let held = host.collection.contentOffset.y
        try await Task.sleep(for: .milliseconds(400))
        #expect(abs(host.collection.contentOffset.y - held) < 1, "the view kept moving under the finger")
        #expect(!host.state.isFollowing)
        host.close()
    }

    /// A chat scrolled up to its first row, by drags a few screens long so the rows at the top are measured as a reader's.
    private static func readerAtTheTop(middle: String) async throws -> TranscriptControllerTests.Host {
        let host = try TranscriptControllerTests.Host(items: rows(middle: middle))
        await host.settle()
        for _ in 0..<200 {
            let above = host.collection.contentOffset.y + host.collection.adjustedContentInset.top
            if above <= 1 { break }
            host.drag(by: -min(above, 2000))
            await host.settle()
        }
        #expect(!host.state.isFollowing)
        return host
    }
}
