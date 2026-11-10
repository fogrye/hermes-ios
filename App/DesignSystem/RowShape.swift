import SwiftUI
import UIKit

/// What decides the height of a list row: how many lines each of its text slots has. A row's shape is worked out from what
/// is known when the row is first drawn and then kept for as long as the row is on screen: data that arrives later (a
/// description, a schedule that rolls over) replaces the text inside the lines the row already has and is cut off at their
/// end, it never adds or removes a line under the reader. A shape decided without the data the row is waiting for
/// (a chat's last message, still being fetched) is not kept: it is worked out again when that data lands, and only then
/// pinned. A row that has left the screen is forgotten and takes its shape from the data of the moment it is drawn again.
///
/// The book is a plain reference the rows read in their bodies (nothing observes it).
@MainActor
final class RowShapes<ID: Hashable, Shape: Equatable> {
    private struct Key: Hashable {
        var id: ID
        var size: DynamicTypeSize
    }

    /// Shapes of the rows on screen.
    private var pinned: [Key: Shape] = [:]
    /// The shape each row was last drawn with while it was not on screen yet (or no longer); only shapes that were decided
    /// from all the data they depend on.
    private var drawn: [Key: Shape] = [:]
    /// The rows on screen.
    private var visible: Set<Key> = []

    /// The shape of row `id`: the one it is pinned to, or else `ideal()` for the data known now. `settled` says the data
    /// `ideal` was worked out from is all there is to wait for; a shape that is not settled is never kept. A new text size
    /// is a new row (everything changes size then).
    func shape(for id: ID, size: DynamicTypeSize, settled: Bool = true, ideal: () -> Shape) -> Shape {
        let key = Key(id: id, size: size)
        if let shape = pinned[key] { return shape }
        let shape = ideal()
        if settled {
            if visible.contains(key) { pinned[key] = shape } else { drawn[key] = shape }
        } else {
            drawn[key] = nil
        }
        return shape
    }

    /// The row is on screen: what it was drawn with (when that was settled) stays until it leaves.
    func appeared(_ id: ID, size: DynamicTypeSize) {
        let key = Key(id: id, size: size)
        visible.insert(key)
        if pinned[key] == nil, let shape = drawn[key] { pinned[key] = shape }
    }

    /// The row left the screen: its next drawing works the shape out again.
    func disappeared(_ id: ID, size: DynamicTypeSize) {
        let key = Key(id: id, size: size)
        visible.remove(key)
        pinned[key] = nil
        drawn[key] = nil
    }

    /// Whether row `id` is pinned (for tests).
    func isPinned(_ id: ID, size: DynamicTypeSize) -> Bool { pinned[Key(id: id, size: size)] != nil }
}

/// How many lines a text needs at a width, as the row will lay it out.
@MainActor
enum RowText {
    /// The lines `text` takes in `font` at `width`, at most `limit`; 0 for an empty text.
    static func lines(_ text: String, font: UIFont, width: CGFloat, limit: Int) -> Int {
        guard !text.isEmpty, limit > 0 else { return 0 }
        guard width > 1 else { return limit }
        let box = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil
        )
        return min(max(Int((box.height / font.lineHeight).rounded()), 1), limit)
    }

    static func subheadline() -> UIFont { .preferredFont(forTextStyle: .subheadline) }
    static func footnote() -> UIFont { .preferredFont(forTextStyle: .footnote) }

    static func body(weight: UIFont.Weight) -> UIFont {
        UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: weight)
    }

    /// The width of the screen the app runs on (iPhone, portrait): lists span it.
    static var screenWidth: CGFloat {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.screen.bounds.width ?? 393
    }

    /// The default leading and trailing inset of a plain list row.
    static let listInset: CGFloat = 20

    /// The width of a list row's content.
    static var rowWidth: CGFloat { screenWidth - 2 * listInset }
}
