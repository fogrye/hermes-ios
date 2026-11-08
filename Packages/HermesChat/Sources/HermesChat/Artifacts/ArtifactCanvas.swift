import Foundation
import HermesMarkdown

public extension Artifact {
    /// The page as a canvas: every version the chat wrote, oldest first. `nil` for anything but an html or svg page.
    var canvasDocument: CanvasDocument? {
        guard kind == .page, let pageKind = HTMLSandbox.kind(forLanguage: language) else { return nil }
        let versions = versions.compactMap { event in
            event.content.map { CanvasVersion(id: event.id, source: $0, date: event.date, anchor: event.itemID) }
        }
        return versions.isEmpty ? nil : CanvasDocument(id: id, kind: pageKind, title: title, versions: versions)
    }
}

public extension ArtifactSet {
    /// The canvases of the chat, newest first.
    var canvases: [CanvasDocument] { artifacts.compactMap(\.canvasDocument) }

    /// The canvas that has a version with this text (compared as `HTMLNetworkChoices.pageKey` does), `nil` when the chat's
    /// pages hold none (a block too small to count as an artifact, or one the derivation has not seen yet).
    func canvas(kind: HTMLSandbox.Kind, source: String) -> CanvasDocument? {
        let key = HTMLNetworkChoices.pageKey(kind: kind, source: source)
        for artifact in artifacts where artifact.kind == .page {
            guard let document = artifact.canvasDocument, document.kind == kind,
                  document.versions.contains(where: { $0.key(kind: kind) == key }) else { continue }
            return document
        }
        return nil
    }
}
