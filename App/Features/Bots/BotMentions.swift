import Foundation
import HermesChat
import HermesCore

/// `@agent` mentions, as Hermes Desktop's Bot Mode does them: typing `@researcher have a look at this` in any chat tells the
/// agent exactly who is meant (profile, title), and the agent composes its own message to that teammate with its
/// `message_agent` tool: the text is never forwarded verbatim, and the reply lands in the teammate's Bot Chat. The phone only
/// identifies: it appends a note to the prompt, resolved against the live roster. (Desktop: `plugins/hermes-bots/plugin.tsx`
/// mention middleware, `data.ts` `resolveRosterMentions`.)
nonisolated enum BotMentions {
    /// Words that never name an agent (broadcasts, the human, and the two names of the primary profile).
    static let reserved: Set<String> = ["all", "everyone", "user", "default", "hermes"]

    // The note's start and end live in `MentionNote` (HermesChat), which also hides it from stored messages.

    /// The mention handle of an agent: its profile name, or `hermes` for the primary profile (Desktop's `botHandle`).
    static func handle(of bot: BotProfile) -> String {
        bot.name == "default" ? "hermes" : bot.name
    }

    /// The mention forms a free-text name reduces to: slugified (`Research Buddy` → `research-buddy`, what autocomplete
    /// inserts) and collapsed (`researchbuddy`); reserved words are dropped.
    static func nameForms(_ value: String?) -> [String] {
        let name = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return [] }
        let slug = name.replacingMatches(of: "[^a-z0-9_-]+", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let collapsed = name.replacingMatches(of: "[^a-z0-9_-]+", with: "")
        var forms: [String] = []
        for form in [slug, collapsed] where isTag(form) && !reserved.contains(form) && !forms.contains(form) { forms.append(form) }
        return forms
    }

    /// Every word that names `bot`: its handle, its profile name and the forms of its titles.
    static func forms(of bot: BotProfile) -> Set<String> {
        var forms: Set<String> = [handle(of: bot), bot.name.lowercased()]
        for friendly in [bot.meta?.title, bot.displayName, bot.title] {
            forms.formUnion(nameForms(friendly))
        }
        return forms
    }

    /// What autocomplete inserts for `bot`: the slug of a real name when it has one, else its handle.
    static func tag(for bot: BotProfile) -> String {
        for friendly in [bot.meta?.title, bot.displayName] {
            if let form = nameForms(friendly).first { return form }
        }
        return handle(of: bot)
    }

    /// Which agent every mention word names, resolved once per roster (the composer asks on every keystroke): a word two
    /// agents answer to is ambiguous and names nobody; `active` (the profile that owns the chat; `nil` is the primary one)
    /// is never a mention of itself.
    struct Directory: Equatable {
        fileprivate var owner: [String: BotProfile] = [:]
        fileprivate var ambiguous: Set<String> = []

        init(roster: [BotProfile], active: String?) {
            let own = active ?? "default"
            for bot in roster where bot.name != own {
                for form in BotMentions.forms(of: bot) {
                    if let existing = owner[form], existing.name != bot.name {
                        ambiguous.insert(form)
                    } else {
                        owner[form] = bot
                    }
                }
            }
        }

        var isEmpty: Bool { owner.isEmpty }

        /// The agent the lower-cased word names.
        func bot(named word: String) -> BotProfile? {
            ambiguous.contains(word) ? nil : owner[word]
        }
    }

    /// The agents `text` mentions, in the order they appear. Code spans and fenced code are prose-free: nothing in them
    /// is a mention.
    static func resolve(_ text: String, in roster: [BotProfile], active: String?) -> [BotProfile] {
        guard text.contains("@") else { return [] }
        let directory = Directory(roster: roster, active: active)
        guard !directory.isEmpty else { return [] }
        var found: [BotProfile] = []
        for mention in mentions(in: text, directory: directory) where !found.contains(where: { $0.name == mention.bot.name }) {
            found.append(mention.bot)
        }
        return found
    }

    /// Every `@agent` in `text` with the span it covers (the `@` and the name), in the order they appear.
    static func mentions(in text: String, directory: Directory) -> [(range: Range<String.Index>, bot: BotProfile)] {
        var found: [(range: Range<String.Index>, bot: BotProfile)] = []
        for token in mentionTokens(in: text) {
            guard let bot = directory.bot(named: token.word) else { continue }
            found.append((token.range, bot))
        }
        return found
    }

    /// The note appended to the prompt (Desktop's wording, so either client's agent reads it the same way).
    static func note(for bots: [BotProfile]) -> String {
        let lines = bots.map { bot -> String in
            let title = (bot.meta?.title ?? bot.title).trimmingCharacters(in: .whitespacesAndNewlines)
            return "@\(handle(of: bot)) = agent profile \"\(bot.name)\"" + (title.isEmpty ? "" : " (\"\(title)\")")
        }
        return MentionNote.prefix + " — the user is referring to: " + lines.joined(separator: "; ")
            + ". If they want one of these agents contacted, compose your own message and send it with your message_agent tool "
            + "(agents on other connected machines are reachable too — the Desktop relays it); never forward the user\u{2019}s text "
            + "verbatim. If this session has no message_agent tool, agent messaging is unavailable here — " + MentionNote.suffix
    }

    /// `text` with the identification note when it mentions agents; unchanged otherwise.
    static func annotated(_ text: String, roster: [BotProfile], active: String?) -> String {
        let mentioned = resolve(text, in: roster, active: active)
        return mentioned.isEmpty ? text : text + note(for: mentioned)
    }

    // MARK: Autocomplete

    /// The agents the word being typed (`@sc`) could be, best first: a prefix of the tag or handle, then of any other name.
    static func suggestions(for word: String, in roster: [BotProfile], active: String?, limit: Int = 6) -> [BotProfile] {
        guard word.first == "@", !word.dropFirst().contains("@"), !word.contains(":") else { return [] }
        let needle = word.dropFirst().lowercased()
        let own = active ?? "default"
        var ranked: [(bot: BotProfile, rank: Int)] = []
        for bot in roster where bot.name != own {
            let primary = [tag(for: bot), handle(of: bot)]
            if needle.isEmpty || primary.contains(where: { $0.hasPrefix(needle) }) {
                ranked.append((bot, 0))
            } else if forms(of: bot).contains(where: { $0.hasPrefix(needle) }) {
                ranked.append((bot, 1))
            }
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.bot.title.localizedCaseInsensitiveCompare(rhs.bot.title) == .orderedAscending
        }
        return ranked.prefix(limit).map(\.bot)
    }

    // MARK: Scanning

    private static func isTag(_ text: String) -> Bool {
        text.range(of: "^[a-z0-9][a-z0-9_-]*$", options: .regularExpression) != nil
    }

    private static let codeSpans = try? NSRegularExpression(pattern: "```[\\s\\S]*?```|`[^`\\n]*`")
    private static let mentionPattern = try? NSRegularExpression(pattern: "(^|\\s)@([a-z0-9][a-z0-9_-]*)", options: [.caseInsensitive])

    /// `text` with fenced code blocks and inline code spans blanked to spaces of the same length, so a match in the
    /// result sits at the same offsets in `text`.
    private static func proseOnly(_ text: String) -> String {
        guard text.contains("`"), let codeSpans else { return text }
        let masked = NSMutableString(string: text)
        for match in codeSpans.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            masked.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
        }
        return masked as String
    }

    /// The lowercased words that follow a word-initial `@` (an e-mail address has none), each with the span of the `@`
    /// and the word in `text`.
    private static func mentionTokens(in text: String) -> [(word: String, range: Range<String.Index>)] {
        guard let mentionPattern else { return [] }
        let prose = proseOnly(text)
        return mentionPattern.matches(in: prose, range: NSRange(prose.startIndex..., in: prose)).compactMap { match in
            let name = match.range(at: 2)
            guard let word = Range(name, in: prose),
                  let span = Range(NSRange(location: name.location - 1, length: name.length + 1), in: text) else { return nil }
            return (String(prose[word]).lowercased(), span)
        }
    }
}

private extension String {
    nonisolated func replacingMatches(of pattern: String, with replacement: String) -> String {
        replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }
}
