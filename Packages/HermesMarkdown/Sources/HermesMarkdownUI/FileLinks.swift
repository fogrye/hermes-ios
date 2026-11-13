import Foundation
import SwiftUI

/// A file or folder an inline code span names, as the host resolved it.
public struct MarkdownFileTarget: Hashable, Sendable {
    /// The path the host opens (absolute on the host's file system).
    public var path: String
    /// The line the text pointed at (`src/main.py:42`).
    public var line: Int?
    public var isFolder: Bool

    public init(path: String, line: Int? = nil, isFolder: Bool = false) {
        self.path = path
        self.line = line
        self.isFolder = isFolder
    }
}

/// What a chat's replies do with file paths: which inline code spans are a file, and what tapping one does. The renderer
/// knows nothing about folders or servers; the host decides (it knows the chat's working folder). Without a value in the
/// environment nothing is linked.
public struct MarkdownFileLinks: Equatable {
    /// Identity for equality (the chat's working folder): the closures change only when this does, so a re-created value
    /// does not re-render every paragraph.
    public var identity: String
    /// The target for the text of an inline code span, or `nil` when it is not a path.
    public var resolve: (String) -> MarkdownFileTarget?
    /// What tapping a file does, told which message (`source`) the text belongs to.
    public var action: @MainActor (MarkdownFileTarget, _ source: String?) -> Void
    /// The message these links are drawn in: a reply sets it for its own blocks, so a tap knows which turn it came from.
    public var source: String?

    public init(
        identity: String,
        resolve: @escaping (String) -> MarkdownFileTarget?,
        open: @escaping @MainActor (MarkdownFileTarget, _ source: String?) -> Void
    ) {
        self.identity = identity
        self.resolve = resolve
        action = open
    }

    /// A tap on a file or folder.
    @MainActor public func open(_ target: MarkdownFileTarget) { action(target, source) }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity && lhs.source == rhs.source }
}

extension EnvironmentValues {
    /// Set by a chat screen whose replies may name files in its working folder.
    @Entry public var markdownFiles: MarkdownFileLinks?
}

/// Where a block can ask how tall the window is that the reader sees it in (set by the transcript). A reference, so the
/// environment value keeps its identity (an environment holding a closure would invalidate every reader on each update); the
/// height is read when a block is drawn, so a rotation is seen without reconfiguring every cell.
@MainActor
public final class MarkdownViewport {
    let height: @MainActor () -> CGFloat?

    public init(height: @escaping @MainActor () -> CGFloat?) { self.height = height }
}

public extension EnvironmentValues {
    /// Set by the transcript, so a block can keep itself shorter than a short (landscape) window.
    @Entry var markdownViewport: MarkdownViewport?
}

/// Marks the run of an inline code span that names a file.
enum InlineFileAttribute: AttributedStringKey {
    typealias Value = MarkdownFileTarget
    static let name = "hermesInlineFile"
}
