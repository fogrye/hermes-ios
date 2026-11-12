import Foundation

/// A steer the gateway took into a running turn is stored as its own `role: user` row with `display_kind` `steer`, and the text
/// is wrapped in a marker for the model (`agent/prompt_builder.py`: `format_steer_marker`):
///
///     [OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; …]
///     <the user's text>
///     [/OUT-OF-BAND USER MESSAGE]
///
/// The REST rows hold the wrapped text (the `session.history` RPC unwraps it). Several steers sent before the turn reached its
/// next boundary are one row, their texts joined by a newline. Hermes Desktop shows the user's own words.
public enum SteerMarker {
    /// `display_kind` of the row.
    public static let displayKind = "steer"
    private static let open = "[OUT-OF-BAND USER MESSAGE"
    private static let close = "[/OUT-OF-BAND USER MESSAGE]"

    /// Whether a stored row is a steer: by its kind, or by the marker for a server that does not name the kind.
    static func isSteer(displayKind: String?, content: String) -> Bool {
        displayKind == Self.displayKind || content.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(open)
    }

    /// The user's words inside the marker; `content` itself (trimmed) when it carries none.
    static func text(in content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(open), let headEnd = trimmed.range(of: "]\n") else { return trimmed }
        var body = trimmed[headEnd.upperBound...]
        if let tail = body.range(of: close, options: .backwards) { body = body[..<tail.lowerBound] }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the stored steer text `stored` carries the steer `text` (the user's own words): it is the text, or the text is
    /// one or more of its lines joined (two steers taken at the same boundary are stored as one row).
    static func carries(_ stored: String, _ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if stored == text { return true }
        return stored.hasPrefix(text + "\n") || stored.hasSuffix("\n" + text) || stored.contains("\n" + text + "\n")
    }
}
