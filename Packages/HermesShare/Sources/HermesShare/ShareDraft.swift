import Foundation

/// A web page or address that was shared.
public struct SharedLink: Equatable, Sendable {
    public var url: URL
    /// The page title, when the host app gave one (Safari does).
    public var title: String?
    /// Text selected on the page, when the host app gave it.
    public var selection: String?

    public init(url: URL, title: String? = nil, selection: String? = nil) {
        self.url = url
        self.title = title
        self.selection = selection
    }
}

/// How what was shared becomes the message the composer starts with.
public enum ShareDraft {
    /// The user's note first, then each piece of shared text, then each link as "Title" over its address (a selection
    /// quoted under it). Pieces are separated by a blank line. An empty share gives an empty string.
    public static func compose(message: String, texts: [String], links: [SharedLink]) -> String {
        var parts: [String] = []
        let note = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { parts.append(note) }
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
        }
        for link in links { parts.append(piece(for: link)) }
        return parts.joined(separator: "\n\n")
    }

    static func piece(for link: SharedLink) -> String {
        var lines: [String] = []
        if let title = link.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != link.url.absoluteString {
            lines.append(title)
        }
        lines.append(link.url.absoluteString)
        var piece = lines.joined(separator: "\n")
        if let selection = link.selection?.trimmingCharacters(in: .whitespacesAndNewlines), !selection.isEmpty {
            let quoted = selection.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            piece += "\n\n" + quoted
        }
        return piece
    }

    /// The host of a link without "www.", for chips and cards.
    public static func displayHost(of url: URL) -> String {
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
