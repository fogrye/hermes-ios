import Foundation

extension ChatViewModel {
    /// The file browser as this chat opens it: in the chat's own folder (the session's cwd, or where a new chat starts), else in
    /// the agent's default folder, with a way to put `@file:` / `@folder:` references into this chat's composer.
    var filesLaunch: FilesLaunch {
        let cwd = workspace.info?.folder ?? target.newChatWorkspace?.cwd
        return FilesLaunch(
            start: cwd.map(FilesStart.folder) ?? .profileDefault,
            profile: target.profile,
            workingFolder: cwd,
            mention: { [composer] reference in composer.mention(reference) }
        )
    }
}
