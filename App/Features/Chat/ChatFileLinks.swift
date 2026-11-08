import HermesChat
import HermesCore
import HermesMarkdownUI
import SwiftUI

/// What a chat screen does with the file paths its replies and tool rows name: which text is a path in the chat's folder and
/// what a tap opens (the file browser on that file). Equal when the folder is: the closures follow the folder, so a re-created
/// value does not re-render every message.
struct ChatFileLinker: Equatable {
    /// The folder the chat runs in (`nil` while the host decides: only absolute paths resolve).
    let folder: String?
    let open: @MainActor (MarkdownFileTarget) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.folder == rhs.folder }

    /// The target of an inline code span (`src/main.py`, `README.md:3`, `docs/`); `nil` when the span is not clearly a path.
    nonisolated func target(forCode code: String) -> MarkdownFileTarget? {
        Self.target(forCode: code, folder: folder)
    }

    nonisolated static func target(forCode code: String, folder: String?) -> MarkdownFileTarget? {
        guard let found = PathDetector.path(inCode: code, cwd: folder),
              let path = PathDetector.resolve(found.text, cwd: folder)
        else { return nil }
        return MarkdownFileTarget(path: path, line: found.line, isFolder: found.isFolder)
    }

    /// The target of a path a tool call was given (the call said whether it is a folder).
    nonisolated func target(for file: ToolFile) -> MarkdownFileTarget? {
        guard let path = PathDetector.resolve(file.path, cwd: folder) else { return nil }
        return MarkdownFileTarget(path: path, isFolder: file.isFolder || file.path.hasSuffix("/"))
    }

    /// The Markdown renderer's side of it.
    var markdown: MarkdownFileLinks {
        let folder = folder
        return MarkdownFileLinks(
            identity: folder ?? "", resolve: { Self.target(forCode: $0, folder: folder) }, open: open
        )
    }

    /// The browser as a path opens it: on the file's folder with the file on top (or on the folder itself).
    static func launch(for target: MarkdownFileTarget, profile: String?, folder: String?) -> FilesLaunch {
        FilesLaunch(
            start: target.isFolder ? .folder(target.path) : .file(target.path), profile: profile, workingFolder: folder
        )
    }
}

extension EnvironmentValues {
    /// Set by a chat screen that can open the files its messages name; `nil` where the dashboard cannot browse files.
    @Entry var chatFiles: ChatFileLinker?
}
