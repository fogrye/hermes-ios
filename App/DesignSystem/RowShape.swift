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
    /// The width the shapes were worked out for: a rotation re-decides them (a line count is a property of the width), once,
    /// when the rows are drawn at the new width, and the rows on screen are pinned to the new ones.
    private var width: CGFloat = 0
    private let currentWidth: () -> CGFloat

    /// `width` tells the width the rows are laid out at (the screen's, by default); tests turn the phone with it.
    init(width: @escaping () -> CGFloat = { RowText.screenWidth }) {
        currentWidth = width
    }

    /// The shape of row `id`: the one it is pinned to, or else `ideal()` for the data known now. `settled` says the data
    /// `ideal` was worked out from is all there is to wait for; a shape that is not settled is never kept. A new text size
    /// is a new row (everything changes size then).
    func shape(for id: ID, size: DynamicTypeSize, settled: Bool = true, ideal: () -> Shape) -> Shape {
        let rowWidth = currentWidth()
        if abs(rowWidth - width) > 0.5 {
            if width > 0 { pinned = [:]; drawn = [:] }
            width = rowWidth
        }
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

    /// The width a list row spans on the screen the app runs on now (the window less its safe area: portrait or landscape).
    static var screenWidth: CGFloat {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let scene else { return 393 }
        let safe = scene.keyWindow?.safeAreaInsets ?? .zero
        return scene.screen.bounds.width - safe.left - safe.right
    }

    /// The default leading and trailing inset of a plain list row.
    static let listInset: CGFloat = 20

    /// The width of a list row's content.
    static var rowWidth: CGFloat { screenWidth - 2 * listInset }
}

// MARK: - Rotation

private struct ListWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// The width of the list the rows sit in (0 until its first layout). Rows that decide their line counts from the width
    /// read it, so a rotation draws them again (`RowShapes` then decides at the new width).
    var listWidth: CGFloat {
        get { self[ListWidthKey.self] }
        set { self[ListWidthKey.self] = newValue }
    }
}

private struct TracksListWidth: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.listWidth, width)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { width = $0 })
    }
}

extension View {
    /// Publishes the list's width to its rows (`\.listWidth`).
    func tracksListWidth() -> some View { modifier(TracksListWidth()) }
}
