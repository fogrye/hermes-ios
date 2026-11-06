import Foundation
import HermesCore

/// Which approval requests may be answered from the Lock Screen or the Dynamic Island, and which only in the app.
///
/// Every approval Hermes asks for is a command its safety rules flagged, so "dangerous" cannot be the test. The rule is
/// the opposite one: an answer on the Lock Screen is offered only when the reader sees the whole command on one line
/// **and** the flagged reason is one of a short list of contained, recoverable ones **and** the command is a plain
/// word list (no pipes, substitutions or globs; no delete, download, privilege or shell word; no target as broad as
/// `/` or `~`). Everything else (deletes, disk and system changes, downloads piped to a shell, credentials, privilege
/// escalation, a request the guardian model denied) shows "Open Hermes to answer" and takes the user to the card. The
/// same check runs again on the request the server holds when "Allow Once" is tapped (`ApprovalAnswerer`), never on
/// what the activity once showed.
///
/// "Allow for this chat" and "Always allow" are never offered outside the app.
nonisolated enum LockScreenApprovalPolicy {
    /// The longest command that fits the Lock Screen card whole.
    static let maxCommandLength = 100

    /// Reasons (Hermes `description`, lowercased) answerable from the Lock Screen: the same command is easy to undo or
    /// stays within the user's own processes and files.
    static let answerableReasons: Set<String> = [
        "world/other-writable permissions",
        "recursive world/other-writable (long flag)",
        "docker restart/stop/kill (container lifecycle)",
        "docker compose restart/stop/kill/down (container lifecycle)",
        "force kill processes",
        "git branch force delete",
    ]

    /// Words (last path component of a command token) that veto an answer whatever the reason says.
    static let vetoedWords: Set<String> = [
        "sudo", "su", "doas", "rm", "rmdir", "unlink", "shred", "mkfs", "dd", "curl", "wget", "nc", "ncat", "scp", "ssh",
        "rsync", "eval", "exec", "source", "sh", "bash", "zsh", "fish", "python", "python3", "node", "perl", "ruby",
        "launchctl", "systemctl", "shutdown", "reboot", "halt", "push", "hermes", "xargs", "find",
    ]

    /// Characters that make a command more than a list of words: control operators, substitutions, redirections, globs.
    private static let shellMetacharacters = CharacterSet(charactersIn: ";|&$`<>(){}[]\\*?!\"'#")

    enum Verdict: Equatable {
        case answerable
        /// Why the answer waits for the app (for tests and logs; the activity only says "Open Hermes to answer").
        case appOnly(String)

        var canAnswerHere: Bool { self == .answerable }
    }

    static func verdict(for request: ApprovalRequest) -> Verdict {
        guard request.choices.contains(.once), request.choices.contains(.deny) else {
            return .appOnly("offers no single answer")
        }
        // A guardian-denied request is reduced to once / deny by the server: the owner must look at it.
        guard request.choices.contains(.session) || request.choices.contains(.always) else {
            return .appOnly("flagged by the guardian")
        }
        let command = request.command.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return .appOnly("no command") }
        guard !command.contains(where: \.isNewline) else { return .appOnly("more than one line") }
        guard command.count <= maxCommandLength else { return .appOnly("too long to show whole") }
        guard command.unicodeScalars.allSatisfy(isPlainScalar) else { return .appOnly("hidden characters") }
        let reason = request.description.lowercased().trimmingCharacters(in: .whitespaces)
        guard answerableReasons.contains(reason) else { return .appOnly("reason: \(reason)") }
        guard command.rangeOfCharacter(from: shellMetacharacters) == nil else { return .appOnly("not a plain command") }
        for token in command.split(whereSeparator: \.isWhitespace).map(String.init) {
            let word = token.split(separator: "/").last.map(String.init)?.lowercased() ?? token
            if vetoedWords.contains(word) { return .appOnly("command uses \(word)") }
            if isBroadTarget(token) { return .appOnly("target too broad: \(token)") }
        }
        return .answerable
    }

    /// `/`, `~`, `..`, `.`, a top-level folder (`/etc`, `/Users`) or anything under `~` that is not named.
    private static func isBroadTarget(_ token: String) -> Bool {
        if token == "." || token == ".." || token.hasPrefix("..") || token.contains("/../") { return true }
        guard token.hasPrefix("/") || token.hasPrefix("~") else { return false }
        if token.hasPrefix("~") { return true }
        return token.split(separator: "/").count <= 1
    }

    /// Control, format (bidi overrides, zero-width) and separator characters can make a command read differently from
    /// what it is; a command containing one is never answered from the Lock Screen.
    private static func isPlainScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: false
        default: true
        }
    }
}
