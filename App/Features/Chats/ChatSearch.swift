import Foundation
import HermesCore

/// How the Chats search reads words. One rule for the rows it filters, the marks it draws and the notes it writes, and the one
/// the server's full-text search follows too (it ignores case and accents and matches the start of every word): a query is
/// its words, a chat matches when every word occurs in one of the texts the row stands for, and the marks sit on those words.
nonisolated enum ChatSearch {
    /// The words of a query, as typed: split at white space, nothing left for an empty or blank query.
    static func words(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static let foldingOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// `text` as it is compared: case, accents and character width ignored.
    static func fold(_ text: String) -> String { text.folding(options: foldingOptions, locale: nil) }

    /// Every word occurs in some text of `fields`. No words match everything.
    static func matches(words: [String], in fields: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let folded = fields.filter { !$0.isEmpty }.map(fold)
        return words.map(fold).allSatisfy { needle in folded.contains { $0.contains(needle) } }
    }

    /// The answers of several agents as one list, best match of each first (rank 0 of every list, then rank 1, …).
    static func interleaved(_ lists: [[SessionSummary]], limit: Int) -> [SessionSummary] {
        var merged: [SessionSummary] = []
        for rank in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where rank < list.count { merged.append(list[rank]) }
        }
        return Array(merged.prefix(limit))
    }

    /// Where the words occur in `text` (case and accents ignored), in text order, overlapping ones merged.
    static func ranges(of words: [String], in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for word in words {
            var from = text.startIndex
            while from < text.endIndex,
                  let range = text.range(of: word, options: foldingOptions, range: from..<text.endIndex) {
                found.append(range)
                from = range.upperBound
            }
        }
        var merged: [Range<String.Index>] = []
        for range in found.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// The texts a chat is searched by besides what `extra` adds (the agent's name, the project, the last message): its title,
    /// the server's preview, the branch and the folder's name. The session's id counts for a word long enough to be a pasted
    /// one (a short word would match half the hex ids of the list).
    static func fields(of session: SessionSummary, words: [String], extra: [String]) -> [String] {
        var fields = [ChatPreview.friendly(session.displayTitle), ChatPreview.friendly(session.preview ?? "")]
        fields.append(contentsOf: [session.gitBranch, session.cwd.map { ($0 as NSString).lastPathComponent }].compactMap { $0 })
        fields.append(contentsOf: extra)
        if words.contains(where: { $0.count >= 6 }) { fields.append(session.id) }
        return fields
    }

    /// The preview a result row is given: the server's snippet of the matched message when the row's own texts (its title and the
    /// line under it) do not show every word, so a chat found by something said in it says what. `last` otherwise.
    static func resultPreview(for session: SessionSummary, last: ChatPreview?, words: [String]) -> ChatPreview? {
        guard let snippet = session.matchSnippet, !words.isEmpty else { return last }
        let shown = RowPreview.resolve(title: session.title, serverPreview: session.preview, last: last)?.text ?? ""
        if matches(words: words, in: [ChatPreview.friendly(session.displayTitle), shown]) { return last }
        return ChatPreview(text: snippet, fromUser: session.matchRole == "user")
    }
}
