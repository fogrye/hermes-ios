import XCTest

/// One element of an accessibility snapshot, copied out so the whole tree is read once (one round trip to the app) and then
/// queried in memory.
struct UXNode {
    var id: String
    var label: String
    var value: String
    var frame: CGRect
    var type: XCUIElement.ElementType
    var enabled: Bool
    var depth: Int
    /// The `transcript.row.*` cell this node is inside, if any.
    var row: String?
    /// Position in the pre-order walk (the node's descendants follow it with a greater depth).
    var index = 0
    /// Index of the parent node (-1 for the root).
    var parent = -1
}

struct UXTree {
    var nodes: [UXNode]
    var window: CGRect

    func first(_ id: String) -> UXNode? { nodes.first { $0.id == id } }
    func all(_ id: String) -> [UXNode] { nodes.filter { $0.id == id } }
    func all(prefix: String) -> [UXNode] { nodes.filter { $0.id.hasPrefix(prefix) } }
    func exists(_ id: String) -> Bool { first(id) != nil }
    func exists(prefix: String) -> Bool { nodes.contains { $0.id.hasPrefix(prefix) } }
    func node(labelContains text: String) -> UXNode? { nodes.first { $0.label.contains(text) } }

    /// Elements that are on screen (a non-empty frame that meets the window).
    func visible(_ node: UXNode) -> Bool {
        !node.frame.isEmpty && node.frame.intersects(window)
    }

    /// The part of `node` that a scroll view it sits in does not clip away (a pill row that scrolls sideways is wider than the
    /// room it has: only the visible part can overlap anything).
    func clipped(_ node: UXNode) -> CGRect {
        var frame = node.frame
        var p = node.parent
        while p >= 0 {
            let ancestor = nodes[p]
            if ancestor.type == .scrollView { frame = frame.intersection(ancestor.frame) }
            p = ancestor.parent
        }
        return frame
    }

    /// The nodes below `node` in the tree.
    func descendants(of node: UXNode) -> [UXNode] {
        var out: [UXNode] = []
        var i = node.index + 1
        while i < nodes.count, nodes[i].depth > node.depth {
            out.append(nodes[i])
            i += 1
        }
        return out
    }

    /// The label of the text inside a node (a bubble's own text is its first static text child).
    func text(in node: UXNode) -> String {
        if !node.label.isEmpty { return node.label }
        return descendants(of: node).first { $0.type == .staticText && !$0.label.isEmpty }?.label ?? ""
    }

    /// The user's bubbles, top to bottom: (text, frame, row id).
    var userBubbles: [(text: String, frame: CGRect, row: String)] {
        all("chat.message.user").map { (text(in: $0), $0.frame, $0.row ?? "") }.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// The assistant's blocks, top to bottom.
    var assistantBlocks: [(text: String, frame: CGRect, row: String)] {
        all("chat.message.assistant").map { (text(in: $0), $0.frame, $0.row ?? "") }.sorted { $0.frame.minY < $1.frame.minY }
    }
}

extension UXCase {
    /// One snapshot of the whole app, flattened. `nil` when the app does not answer.
    func tree() -> UXTree? {
        guard let snapshot = try? app.snapshot() else { return nil }
        var nodes: [UXNode] = []
        var window = CGRect.zero
        func walk(_ element: XCUIElementSnapshot, depth: Int, row: String?, parent: Int) {
            var row = row
            let id = element.identifier
            if id.hasPrefix("transcript.row.") { row = id }
            if element.elementType == .window, window.isEmpty { window = element.frame }
            let me = nodes.count
            nodes.append(UXNode(
                id: id, label: element.label, value: (element.value as? String) ?? "", frame: element.frame,
                type: element.elementType, enabled: element.isEnabled, depth: depth, row: row, index: me, parent: parent
            ))
            for child in element.children { walk(child, depth: depth + 1, row: row, parent: me) }
        }
        walk(snapshot, depth: 0, row: nil, parent: -1)
        return UXTree(nodes: nodes, window: window)
    }
}
