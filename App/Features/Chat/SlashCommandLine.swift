import Foundation

/// A typed slash command: `/name argument…`, split the way the server splits it (`shared/src/slash.ts`).
nonisolated struct SlashCommandLine: Equatable {
    /// Lower-cased, without the slash.
    var name: String
    /// What follows the name (trimmed; its interior, newlines included, is kept).
    var argument: String

    /// `nil` for prose: no leading `/`, a bare `/`, or a path (`/usr/local`).
    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "/" else { return nil }
        let word = trimmed.dropFirst().prefix { !$0.isWhitespace }
        guard !word.isEmpty, !word.contains("/") else { return nil }
        name = word.lowercased()
        argument = String(trimmed.dropFirst(1 + word.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The command a name stands for when it is one of the phone's own commands (aliases resolved).
    var canonicalName: String {
        Self.aliases[name] ?? name
    }

    private static let aliases = [
        "reset": "new", "fork": "branch", "compact": "compress", "s": "steer", "q": "queue", "background": "bg", "tasks": "agents",
        "sessions": "resume", "switch": "resume",
    ]

    /// What the desktop says about a command that has no place on a phone (`UNAVAILABLE_MESSAGE`).
    static func unavailableMessage(command: String, disposition: String) -> String? {
        switch disposition {
        case "terminal": "\(command) is only available in the terminal interface."
        case "messaging": "\(command) is only used from messaging platforms."
        case "settings": "\(command) is managed from the app's settings."
        case "composer-voice": "Voice chat is not available in this app."
        case "advanced": "\(command) is not shown in the app. Use the relevant control or the terminal interface instead."
        default: nil
        }
    }
}
