import HermesMarkdown
import SwiftUI

/// Finds the canvas a page of a reply belongs to: the same page as the chat revised it over several turns, so the viewer
/// can step through its versions. The chat screen provides one (it knows the transcript); where there is none (a preview
/// outside a chat) a page is a canvas of one version.
///
/// A class, so an environment holding it compares by identity and never redraws the blocks that read it; it holds no
/// screen, only the closure its owner made (which keeps its owner weakly).
@MainActor
public final class CanvasResolver {
    private let lookup: @MainActor (HTMLSandbox.Kind, String) async -> CanvasDocument?

    public init(lookup: @escaping @MainActor (HTMLSandbox.Kind, String) async -> CanvasDocument?) {
        self.lookup = lookup
    }

    /// The canvas that has a version with this source, `nil` when the chat does not know the page.
    public func canvas(kind: HTMLSandbox.Kind, source: String) async -> CanvasDocument? {
        await lookup(kind, source)
    }
}

public extension EnvironmentValues {
    /// Set by a chat screen; see `CanvasResolver`.
    @Entry var canvasResolver: CanvasResolver?
}
