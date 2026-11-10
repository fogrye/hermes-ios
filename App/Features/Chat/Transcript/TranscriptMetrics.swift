import CoreGraphics

/// The heights and positions of the transcript's items, as pure data (the collection layout draws from it, the tests read
/// it).
///
/// Every item has a height. A measured one is what its cell reported; before that it is the *provisional* height it got when
/// it joined: the average of the measured ones at that moment. A provisional height never moves by itself (a later average
/// changes nothing already placed), so the only thing that ever moves an item is its own measurement, and the layout
/// compensates for exactly that (see `TranscriptLayout`).
nonisolated struct TranscriptMetrics {
    private struct Size {
        var height: CGFloat
        var measured: Bool
    }

    /// Space above the first item.
    let topPadding: CGFloat
    /// Space below the last item.
    let bottomPadding: CGFloat
    /// What a provisional height is while nothing has been measured.
    let defaultEstimate: CGFloat
    /// Heights are kept on this grid (1 / display scale), so sums are exact and nothing flickers by a sub-pixel.
    let pixel: CGFloat

    private(set) var ids: [String] = []
    private(set) var indexByID: [String: Int] = [:]
    /// Top of every item in content coordinates (no bottom alignment applied).
    private(set) var tops: [CGFloat] = []
    private var heights: [CGFloat] = []
    /// `topPadding` plus every height plus `bottomPadding`: the content's own height.
    private(set) var total: CGFloat

    private var sizes: [String: Size] = [:]
    private var measuredSum: CGFloat = 0
    private var measuredCount = 0

    init(topPadding: CGFloat, bottomPadding: CGFloat = 0, defaultEstimate: CGFloat = 120, pixel: CGFloat = 1) {
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
        self.defaultEstimate = defaultEstimate
        self.pixel = pixel
        total = topPadding + bottomPadding
    }

    var count: Int { ids.count }

    /// The height a joining item gets: the average measured height, or the default before anything was measured.
    var estimate: CGFloat {
        measuredCount > 0 ? snap(measuredSum / CGFloat(measuredCount)) : defaultEstimate
    }

    func height(at index: Int) -> CGFloat { heights[index] }

    func top(at index: Int) -> CGFloat { tops[index] }

    func bottom(at index: Int) -> CGFloat { tops[index] + heights[index] }

    func isMeasured(_ id: String) -> Bool { sizes[id]?.measured ?? false }

    func index(of id: String) -> Int? { indexByID[id] }

    /// Replaces the items. Heights of the ones that stay are kept; new ones get the current estimate.
    mutating func replaceIDs(_ new: [String]) {
        guard new != ids else { return }
        let estimate = estimate
        var kept: [String: Size] = [:]
        kept.reserveCapacity(new.count)
        for id in new { kept[id] = sizes[id] ?? Size(height: estimate, measured: false) }
        sizes = kept
        ids = new
        measuredSum = 0
        measuredCount = 0
        for size in kept.values where size.measured {
            measuredSum += size.height
            measuredCount += 1
        }
        rebuildIndex()
        rebuild()
    }

    /// Records what the cell of `id` measured. Returns how much the item's height changed (0 when it is unknown or the
    /// height is the same).
    @discardableResult
    mutating func setMeasured(_ height: CGFloat, for id: String) -> CGFloat {
        guard let old = sizes[id], let index = indexByID[id] else { return 0 }
        let new = snap(height)
        if old.measured { measuredSum += new - old.height } else {
            measuredSum += new
            measuredCount += 1
        }
        sizes[id] = Size(height: new, measured: true)
        guard new != old.height else { return 0 }
        heights[index] = new
        rebuildTops(from: index)
        return new - old.height
    }

    /// Forgets every measurement (the width or the type size changed): every item is provisional again, at the height it
    /// had. Nothing moves by the reset itself, so the reader's place holds until a row is measured again (a row measured
    /// above what the reader sees then moves the view by its change, as when scrolling into unmeasured rows), whereas
    /// resetting to a guess would move every row above the reader at once.
    mutating func resetMeasurements() {
        measuredSum = 0
        measuredCount = 0
        for id in ids { sizes[id]?.measured = false }
        rebuild()
    }

    /// The items whose frames intersect `[minY, maxY]` (content coordinates, no bottom alignment).
    func indices(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        guard !ids.isEmpty, maxY >= minY else { return 0..<0 }
        // First item whose bottom is at or below minY.
        var low = 0
        var high = ids.count
        while low < high {
            let mid = (low + high) / 2
            if bottom(at: mid) < minY { low = mid + 1 } else { high = mid }
        }
        var end = low
        while end < ids.count, tops[end] <= maxY { end += 1 }
        return low..<end
    }

    private func snap(_ value: CGFloat) -> CGFloat {
        (value / pixel).rounded(.up) * pixel
    }

    private mutating func rebuild() {
        heights = ids.map { sizes[$0]?.height ?? estimate }
        tops = []
        tops.reserveCapacity(ids.count)
        rebuildTops(from: 0)
    }

    /// Recomputes the tops from `start` on (every height before it is unchanged).
    private mutating func rebuildTops(from start: Int) {
        var y = start == 0 ? topPadding : tops[start - 1] + heights[start - 1]
        if tops.count < ids.count { tops.append(contentsOf: repeatElement(0, count: ids.count - tops.count)) }
        for index in start..<ids.count {
            tops[index] = y
            y += heights[index]
        }
        total = y + bottomPadding
    }

    private mutating func rebuildIndex() {
        var index: [String: Int] = [:]
        index.reserveCapacity(ids.count)
        for (i, id) in ids.enumerated() { index[id] = i }
        indexByID = index
    }
}
