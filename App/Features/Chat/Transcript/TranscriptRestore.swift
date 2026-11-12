import CoreGraphics

/// The arithmetic of keeping a reading position (`TranscriptPosition`), apart from any view: which rows to remember for a
/// reader whose screen starts at some entry, and where the view goes when the rows come back.
nonisolated enum TranscriptRestore {
    /// How much of a row has to stay below the top of the screen when it is put back (pt): a row that got shorter since (a
    /// smaller type size) still shows, instead of leaving the screen with its top far above it.
    static let minimumVisible: CGFloat = 24

    /// The rows to remember for a reader whose first visible entry is `ids[first]`: that entry and the stable ones before it,
    /// nearest first, each with where its top is relative to `visibleTop` (negative: above it). Unstable entries (the status
    /// line, a request card, a message that is still on its way) are not remembered: they are not there the next time.
    static func anchors(
        ids: [String], first: Int, visibleTop: CGFloat, isStable: (String) -> Bool, frame: (String) -> CGRect?
    ) -> [TranscriptPosition.Anchor] {
        var anchors: [TranscriptPosition.Anchor] = []
        var index = min(first, ids.count - 1)
        while index >= 0, anchors.count < TranscriptPosition.depth {
            let id = ids[index]
            if isStable(id), let frame = frame(id) { anchors.append(.init(id: id, offset: Double(frame.minY - visibleTop))) }
            index -= 1
        }
        return anchors
    }

    /// The lowest place a row's top may have on screen: above the screen by all but `minimumVisible` of its height, so that a
    /// row that is shorter than it was when its place was saved (a smaller type size, an edit) still shows.
    static func lowestOffset(forHeight height: CGFloat) -> CGFloat {
        -(height - min(height, minimumVisible))
    }

    /// Where the view goes: the row it lands on, where that row's top is relative to the top of the screen (`offset`, after the
    /// adjustment for a row that got shorter; `saved` as it was remembered) and the content offset that puts it there.
    struct Target: Equatable {
        var id: String
        var offset: CGFloat
        var saved: CGFloat
        var contentOffset: CGFloat
    }

    /// The place the first remembered row that is still there goes back to (`topInset` below the top of the view). `nil` when
    /// none of the rows is there any more: the transcript opens at its end.
    static func target(for position: TranscriptPosition, topInset: CGFloat, frame: (String) -> CGRect?) -> Target? {
        for anchor in position.anchors {
            guard let frame = frame(anchor.id) else { continue }
            let saved = CGFloat(anchor.offset)
            let offset = max(saved, lowestOffset(forHeight: frame.height))
            return Target(id: anchor.id, offset: offset, saved: saved, contentOffset: frame.minY - offset - topInset)
        }
        return nil
    }
}
