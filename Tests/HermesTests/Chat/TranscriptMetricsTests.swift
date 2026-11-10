import CoreGraphics
import Testing
@testable import Hermes

/// The heights the transcript's layout draws from: a measured item is what its cell reported, a provisional one is the
/// average at the moment it joined and never moves by itself.
@Suite("TranscriptMetrics")
struct TranscriptMetricsTests {
    private func metrics(_ ids: [String], top: CGFloat = 8, bottom: CGFloat = 16) -> TranscriptMetrics {
        var metrics = TranscriptMetrics(topPadding: top, bottomPadding: bottom, defaultEstimate: 100, pixel: 0.5)
        metrics.replaceIDs(ids)
        return metrics
    }

    @Test("unmeasured items stack at the default estimate between the paddings")
    func defaultEstimate() {
        let metrics = metrics(["a", "b", "c"])
        #expect(metrics.tops == [8, 108, 208])
        #expect(metrics.total == CGFloat(324))
    }

    @Test("a measurement moves only what is below it and reports how much it changed")
    func measuring() {
        var metrics = metrics(["a", "b", "c"])
        #expect(metrics.setMeasured(40, for: "b") == -60)
        #expect(metrics.tops == [8, 108, 148])
        #expect(metrics.total == CGFloat(264))
        #expect(metrics.setMeasured(40, for: "b") == 0)
        #expect(metrics.setMeasured(12, for: "gone") == 0)
        #expect(metrics.isMeasured("b") && !metrics.isMeasured("a"))
    }

    @Test("heights are kept on the pixel grid, rounded up")
    func pixelGrid() {
        var metrics = metrics(["a"])
        metrics.setMeasured(40.2, for: "a")
        #expect(metrics.height(at: 0) == 40.5)
    }

    @Test("a joining item gets the average measured height, and that never changes what is already placed")
    func provisionalHeightsStay() {
        var metrics = metrics(["a", "b"])
        metrics.setMeasured(60, for: "a")
        metrics.setMeasured(80, for: "b")
        metrics.replaceIDs(["new", "a", "b"])
        #expect(metrics.height(at: 0) == 70)
        metrics.setMeasured(300, for: "a")
        #expect(metrics.height(at: 0) == 70, "a later average does not move a provisional height")
        #expect(metrics.height(at: 1) == 300 && metrics.height(at: 2) == 80, "measured ones are kept across a replace")
    }

    @Test("removed items are forgotten, kept ones keep their place order")
    func replace() {
        var metrics = metrics(["a", "b", "c"])
        metrics.setMeasured(30, for: "c")
        metrics.replaceIDs(["c"])
        #expect(metrics.ids == ["c"] && metrics.index(of: "c") == 0 && metrics.index(of: "a") == nil)
        #expect(metrics.tops == [8])
    }

    @Test("a reset makes every item provisional again, at the height it had: nothing moves by itself")
    func reset() {
        var metrics = metrics(["a", "b", "c"])
        metrics.setMeasured(30, for: "a")
        metrics.setMeasured(400, for: "b")
        let tops = metrics.tops
        let total = metrics.total
        metrics.resetMeasurements()
        #expect(!metrics.isMeasured("a") && !metrics.isMeasured("b"))
        #expect(metrics.height(at: 0) == 30 && metrics.height(at: 1) == 400 && metrics.height(at: 2) == 100)
        #expect(metrics.tops == tops && metrics.total == total)
        // A joining item no longer averages the old measurements.
        metrics.replaceIDs(["new", "a", "b", "c"])
        #expect(metrics.height(at: 0) == 100)
        // Measuring again reports the change from the kept height.
        #expect(metrics.setMeasured(36, for: "a") == 6)
    }

    @Test("the visible range is found by position")
    func visibleRange() {
        var metrics = metrics((0..<10).map(String.init))
        for index in 0..<10 { metrics.setMeasured(50, for: String(index)) }
        // Items sit at 8, 58, 108, …
        #expect(metrics.indices(from: 0, to: 7).isEmpty)
        #expect(metrics.indices(from: 60, to: 120) == 1..<3)
        #expect(metrics.indices(from: 500, to: 900) == 9..<10)
        #expect(metrics.indices(from: 9000, to: 9100).isEmpty)
    }
}
