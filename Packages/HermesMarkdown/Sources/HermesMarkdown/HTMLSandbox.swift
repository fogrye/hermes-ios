import Foundation

/// What a ```` ```html ```` or ```` ```svg ```` block needs to be shown as a page: whether it can be, the document to load
/// and the policy it runs under. The policy is enforced by the web view's own loader (as a response header), never by
/// the page, so nothing the markup does can lift it.
public enum HTMLSandbox {
    public enum Kind: Hashable, Sendable {
        case html, svg
    }

    /// The kind of preview a fenced block's language asks for, `nil` for anything else.
    public static func kind(forLanguage language: String?) -> Kind? {
        switch language?.lowercased().trimmingCharacters(in: .whitespaces) {
        case "html", "htm", "xhtml", "html5", "language-html": .html
        case "svg", "language-svg": .svg
        default: nil
        }
    }

    /// A block worth a Preview button: the language says so and the source is not empty.
    public static func isPreviewable(language: String?, source: String) -> Bool {
        kind(forLanguage: language) != nil && !source.allSatisfy(\.isWhitespace)
    }

    /// The complete page for `source`: SVG is placed on a white page, a fragment of HTML gets a document around it,
    /// a whole document is left as written (with a viewport added when it has none).
    public static func document(source: String, kind: Kind) -> String {
        switch kind {
        case .svg:
            return skeleton(head: svgStyle, body: source)
        case .html:
            let lower = source.lowercased()
            let headRange = lower.range(of: "<head[\\s>]", options: .regularExpression)
            let isDocument = lower.contains("<html") || lower.contains("<!doctype") || headRange != nil
            guard isDocument else { return skeleton(head: fragmentStyle, body: source) }
            guard !lower.contains("name=\"viewport\""), !lower.contains("name='viewport'"), let head = headRange,
                  let close = lower[head.lowerBound...].firstIndex(of: ">") else { return source }
            // The same offsets index `source` (lowercasing keeps ASCII markup in place) unless non-ASCII case mapping
            // changed lengths: then leave the document alone.
            guard lower.count == source.count else { return source }
            let offset = lower.distance(from: lower.startIndex, to: lower.index(after: close))
            var result = source
            result.insert(contentsOf: viewport, at: result.index(result.startIndex, offsetBy: offset))
            return result
        }
    }

    /// The `Content-Security-Policy` the page is served with.
    ///
    /// Without network (the default): inline script and style run, `data:` and `blob:` images, media and fonts load,
    /// and nothing else leaves the page: no requests (`connect-src`), frames, plugins, form posts or `<base>`.
    /// With network the page may load what it asks for, but still no frames, plugins or form posts.
    public static func contentSecurityPolicy(allowNetwork: Bool) -> String {
        if allowNetwork {
            return "default-src * data: blob: 'unsafe-inline' 'unsafe-eval'; frame-src 'none'; object-src 'none'; form-action 'none'"
        }
        return [
            "default-src 'none'", "script-src 'unsafe-inline' 'unsafe-eval'", "style-src 'unsafe-inline'",
            "img-src data: blob:", "media-src data: blob:", "font-src data:", "connect-src 'none'", "frame-src 'none'",
            "object-src 'none'", "base-uri 'none'", "form-action 'none'",
        ].joined(separator: "; ")
    }

    // MARK: Pieces

    private static let viewport = #"<meta name="viewport" content="width=device-width, initial-scale=1">"#

    private static let svgStyle = """
    <style>
    html, body { margin: 0; padding: 0; background: #fff; }
    body { display: flex; justify-content: center; align-items: center; min-height: 100vh; }
    svg { max-width: 100%; height: auto; }
    svg:not([width]) { width: 100%; }
    </style>
    """

    private static let fragmentStyle = """
    <style>
    html { background: #fff; color: #000; }
    body { margin: 16px; font: -apple-system-body; font-family: -apple-system, system-ui, sans-serif; }
    </style>
    """

    private static func skeleton(head: String, body: String) -> String {
        """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        \(viewport)
        \(head)
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }
}
