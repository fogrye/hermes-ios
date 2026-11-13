import Foundation

/// What a ```` ```html ```` or ```` ```svg ```` block needs to be shown as a page: whether it can be, the document to load
/// and the policy it runs under. The policy is enforced by the web view's own loader (as a response header), never by
/// the page, so nothing the markup does can lift it.
public enum HTMLSandbox {
    public enum Kind: String, Hashable, Sendable {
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

    /// A block shown as a page: the language says so and the source is not empty.
    public static func isPreviewable(language: String?, source: String) -> Bool {
        kind(forLanguage: language) != nil && !source.allSatisfy(\.isWhitespace)
    }

    /// The complete page for `source`: SVG is placed on a white page, a fragment of HTML gets a document around it,
    /// a whole document is left as written (with a viewport added when it has none).
    public static func document(source: String, kind: Kind) -> String {
        document(source: source, kind: kind, viewport: viewport)
    }

    private static func document(source: String, kind: Kind, viewport: String) -> String {
        switch kind {
        case .svg:
            return skeleton(head: svgStyle, body: source, viewport: viewport)
        case .html:
            let lower = source.lowercased()
            let headRange = lower.range(of: "<head[\\s>]", options: .regularExpression)
            let isDocument = lower.contains("<html") || lower.contains("<!doctype") || headRange != nil
            guard isDocument else { return skeleton(head: fragmentStyle, body: source, viewport: viewport) }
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

    /// `document(source:kind:)` for a page that a reply draws in place (`::preview`), with the theme Hermes Desktop hands such
    /// a widget (`themePrelude` in `inline-preview-directive.tsx`): the tokens `--foreground`, `--muted-foreground`,
    /// `--accent`, `--border` and `--card`, the app's colour scheme, the system font, no margin (a 12 pt padding the page can
    /// replace, see `widgetThemeStyle`) and a transparent background.
    /// They come first in the head, so the page's own styles override every one of them, and a standalone page keeps its
    /// design. The card in the reply and the full-screen viewer both load this document (`widgetThemeStyle` is the one
    /// source), on the system background: light values in light appearance, dark values in dark.
    public static func widgetDocument(source: String, kind: Kind) -> String {
        guard kind == .html else { return document(source: source, kind: kind) }
        let page = document(source: source, kind: kind, viewport: widgetViewport)
        let lower = page.lowercased()
        // The same offsets index `page` unless non-ASCII case mapping changed lengths: then leave the document alone.
        guard lower.count == page.count else { return page }
        func insert(_ text: String, afterTagMatching pattern: String) -> String? {
            guard let tag = lower.range(of: pattern, options: .regularExpression),
                  let close = lower[tag.lowerBound...].firstIndex(of: ">") else { return nil }
            var result = page
            let offset = lower.distance(from: lower.startIndex, to: lower.index(after: close))
            result.insert(contentsOf: text, at: result.index(result.startIndex, offsetBy: offset))
            return result
        }
        return insert(widgetThemeStyle, afterTagMatching: "<head[\\s>]")
            ?? insert("<head>\(widgetThemeStyle)</head>", afterTagMatching: "<html[\\s>]")
            ?? widgetThemeStyle + page
    }

    /// The `Content-Security-Policy` the page is served with.
    ///
    /// Without network (the default): inline script and style run, `data:` and `blob:` images, media and fonts load,
    /// and nothing else leaves the page: no requests (`connect-src`), frames, plugins, form posts or `<base>`.
    /// With network the page may load what it asks for from the internet: scripts, styles, fonts, images, media,
    /// `fetch`/XHR/WebSocket and frames (an embedded video player is a frame). Plugins, form posts and `<base>` stay off.
    public static func contentSecurityPolicy(allowNetwork: Bool) -> String {
        if allowNetwork {
            return [
                "default-src * data: blob: 'unsafe-inline' 'unsafe-eval'",
                "script-src * data: blob: 'unsafe-inline' 'unsafe-eval'", "style-src * data: blob: 'unsafe-inline'",
                "img-src * data: blob:", "media-src * data: blob:", "font-src * data: blob:",
                "connect-src * data: blob:", "frame-src * data: blob:", "child-src * data: blob:", "worker-src * blob:",
                "object-src 'none'", "base-uri 'none'", "form-action 'none'",
            ].joined(separator: "; ")
        }
        return [
            "default-src 'none'", "script-src 'unsafe-inline' 'unsafe-eval'", "style-src 'unsafe-inline'",
            "img-src data: blob:", "media-src data: blob:", "font-src data:", "connect-src 'none'", "frame-src 'none'",
            "object-src 'none'", "base-uri 'none'", "form-action 'none'",
        ].joined(separator: "; ")
    }

    /// The origin a page with network access is loaded from (`loadHTMLString(_:baseURL:)`). Embedded players and
    /// other services refuse a page with no origin or a custom-scheme one (YouTube answers error 152/153 when the
    /// request carries no valid `Referer`), so a network page claims an `https` origin. The `.invalid` TLD (RFC 2606)
    /// never resolves: the page cannot reach a real server through its own origin.
    public static let networkBaseURL = URL(string: "https://hermes-preview.invalid/")!

    /// `html` preceded by a document start that carries `policy` as a `<meta http-equiv>`, for pages that are not
    /// served by the loader and so have no header. The HTML parser ignores the repeated doctype, `<html>` and
    /// `<head>` of a document that follows, so the policy is in force before any markup of the page is parsed and
    /// cannot be removed by it (a policy outlives its `<meta>`).
    public static func guarded(_ html: String, policy: String) -> String {
        let attribute = policy.replacingOccurrences(of: "\"", with: "&quot;")
        return "<!doctype html><html><head><meta http-equiv=\"Content-Security-Policy\" content=\"\(attribute)\">" + html
    }

    // MARK: Pieces

    private static let viewport = #"<meta name="viewport" content="width=device-width, initial-scale=1">"#

    /// A widget page opens fitted to the width: a page whose content is wider than the screen (a fixed 1060-wide chart) is
    /// scaled down to fit when it has loaded, before it is first drawn, and pinch zooms in from there; a page that fits (every
    /// responsive one) keeps scale 1. WebKit does not shrink a page that has a `width=device-width` viewport by itself.
    /// The script only touches the tag it comes with, so a page that has its own viewport is left alone.
    private static let widgetViewport = """
    <meta name="viewport" content="width=device-width, initial-scale=1" data-hermes-fit>
    <script>document.addEventListener('DOMContentLoaded', function () { \
    var tag = document.querySelector('meta[data-hermes-fit]'); \
    var wide = Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0); \
    if (tag && wide > window.innerWidth + 1) { \
    var scale = (window.innerWidth / wide).toFixed(3); \
    tag.content = 'width=device-width, initial-scale=' + scale + ', minimum-scale=' + scale; } });</script>
    """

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

    /// The theme of a widget page: the one stylesheet the card and the viewer share. Light values by default, the dark set
    /// under `prefers-color-scheme: dark` (the web view follows the app's appearance for a widget page). The body has no margin
    /// but 12 pt of padding, so a page that sets none (a card box, a heading) does not touch the edge of the card or of the
    /// safe area; `:where` gives that padding no weight, so any `body` rule of the page's own replaces it (`padding: 0` for a
    /// page that fills the edge).
    public static let widgetThemeStyle = """
    <style>
    :root { color-scheme: light dark; --foreground: #1c1c1e; --muted-foreground: #6c6c70; --accent: #007aff; \
    --border: #d8d8dc; --card: #f4f4f6; }
    @media (prefers-color-scheme: dark) { :root { --foreground: #f2f2f7; --muted-foreground: #98989f; --accent: #0a84ff; \
    --border: #38383a; --card: #1c1c1e; } }
    html, body { margin: 0; background: transparent; color: var(--foreground); \
    font-family: -apple-system, system-ui, sans-serif; }
    :where(body) { padding: 12px; box-sizing: border-box; }
    </style>
    """

    private static func skeleton(head: String, body: String, viewport: String) -> String {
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
