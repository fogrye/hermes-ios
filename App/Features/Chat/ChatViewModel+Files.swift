import Foundation

extension ChatViewModel {
    /// The file browser as this chat opens it: in the agent's default folder (`workingFolder` and `start: .folder(…)` once the
    /// chat's own folder is known to the screen), with a way to put `@file:` / `@folder:` references into this chat's composer.
    var filesLaunch: FilesLaunch {
        FilesLaunch(start: .profileDefault, profile: target.profile, mention: { [composer] reference in composer.mention(reference) })
    }
}
