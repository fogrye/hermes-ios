import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// What a chat screen does with the files its messages name: which text is a path in the chat's folder, and what a tap on a
/// path, an attachment chip or a delivered file opens (the file viewer; a folder opens the file browser). Equal when the folder
/// is: the closures follow the folder, so a re-created value does not re-render every message.
struct ChatFileLinker: Equatable {
    /// The folder the chat runs in (`nil` while the host decides: only absolute paths resolve).
    let folder: String?
    /// Paths in replies and tool rows are linked (the dashboard can browse files); attachments and deliveries always open.
    let linksPaths: Bool
    /// A path or folder a reply or a tool row names, told which message it is in.
    let open: @MainActor (MarkdownFileTarget, _ source: String?) -> Void
    /// A file a message carries (an attachment chip or picture), told which message it is in.
    let openAttachment: @MainActor (MessageAttachment, _ source: String) -> Void
    /// A file a reply delivers with a `MEDIA:` tag.
    let openMedia: @MainActor (_ path: String, _ source: String?) -> Void
    /// A page a reply draws with `::preview`, opened in the viewer (themed there as the card is).
    var openPreview: @MainActor (_ path: String, _ source: String?) -> Void = { _, _ in }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.folder == rhs.folder && lhs.linksPaths == rhs.linksPaths }

    /// The target of an inline code span (`src/main.py`, `README.md:3`, `docs/`); `nil` when the span is not clearly a path.
    nonisolated func target(forCode code: String) -> MarkdownFileTarget? {
        linksPaths ? Self.target(forCode: code, folder: folder) : nil
    }

    nonisolated static func target(forCode code: String, folder: String?) -> MarkdownFileTarget? {
        guard let found = PathDetector.path(inCode: code, cwd: folder),
              let path = PathDetector.resolve(found.text, cwd: folder)
        else { return nil }
        return MarkdownFileTarget(path: path, line: found.line, isFolder: found.isFolder)
    }

    /// The target of a path a tool call was given (the call said whether it is a folder).
    nonisolated func target(for file: ToolFile) -> MarkdownFileTarget? {
        guard linksPaths, let path = PathDetector.resolve(file.path, cwd: folder) else { return nil }
        return MarkdownFileTarget(path: path, isFolder: file.isFolder || file.path.hasSuffix("/"))
    }

    /// The Markdown renderer's side of it.
    var markdown: MarkdownFileLinks? {
        guard linksPaths else { return nil }
        let linker = self
        return MarkdownFileLinks(
            identity: folder ?? "", resolve: { linker.target(forCode: $0) }, open: open
        )
    }
}

extension EnvironmentValues {
    /// Set by a chat screen; what a message's files and folders open.
    @Entry var chatFiles: ChatFileLinker?
}
