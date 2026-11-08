import Foundation
import HermesCore

extension ChatViewModel {
    /// The folder this chat runs in, or a new chat will: the session's folder, else the one a project or "Run In" picked.
    /// `nil` when the host decides (the agent's default folder).
    var workspaceFolder: String? { workspace.info?.folder ?? target.newChatWorkspace?.cwd }

    /// The file browser as this chat opens it: in the chat's own folder (the session's cwd, or where a new chat starts), else in
    /// the agent's default folder, with a way to put `@file:` / `@folder:` references into this chat's composer.
    var filesLaunch: FilesLaunch { filesLaunch(picking: false) }

    /// `picking`: the composer's "Files in <project>", where a tap on a file is the choice.
    func filesLaunch(picking: Bool) -> FilesLaunch {
        let cwd = workspaceFolder
        return FilesLaunch(
            start: cwd.map(FilesStart.folder) ?? .profileDefault,
            profile: target.profile,
            workingFolder: cwd,
            picksMention: picking,
            mention: { [composer] reference in composer.mention(reference) }
        )
    }

    /// The "+" menu's entry into the chat's folder: "Files in Beacon", or in the folder's name when no project owns it.
    var workspaceFilesTitle: String {
        if let name = workspace.info?.name { return "Files in \(name)" }
        if let folder = workspaceFolder { return "Files in \(FilePaths.name(of: folder))" }
        return "Files"
    }
}
