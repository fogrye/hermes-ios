import Foundation
import HermesMarkdown
import Testing

@Suite("HTMLSandbox")
struct HTMLSandboxTests {
    @Test("languages that get a preview")
    func kinds() {
        #expect(HTMLSandbox.kind(forLanguage: "html") == .html)
        #expect(HTMLSandbox.kind(forLanguage: "HTML") == .html)
        #expect(HTMLSandbox.kind(forLanguage: "htm") == .html)
        #expect(HTMLSandbox.kind(forLanguage: "svg") == .svg)
        #expect(HTMLSandbox.kind(forLanguage: "xml") == nil)
        #expect(HTMLSandbox.kind(forLanguage: nil) == nil)
        #expect(HTMLSandbox.isPreviewable(language: "html", source: "<p>x</p>"))
        #expect(!HTMLSandbox.isPreviewable(language: "html", source: "  \n"))
        #expect(!HTMLSandbox.isPreviewable(language: "swift", source: "<p>x</p>"))
    }

    @Test("a reply that is only an HTML document, with no fence, becomes an html block")
    func rawDocumentReply() {
        let page = "<!DOCTYPE html>\n<html><body><h1>Hi</h1></body></html>"
        #expect(MarkdownParser.parse(page) == [.codeBlock(language: "html", code: page)])
        #expect(MarkdownParser.parse("\n  " + page) == [.codeBlock(language: "html", code: page)])
        // Still being written: everything so far is the document.
        let partial = "<html>\n<body>\n<p>Wr"
        #expect(MarkdownParser.parse(partial) == [.codeBlock(language: "html", code: partial)])
        // Text after the closing tag is Markdown again.
        #expect(
            MarkdownParser.parse(page + "\n\nDone.")
                == [.codeBlock(language: "html", code: page), .paragraph(text: "Done.")]
        )
    }

    @Test("HTML that does not open the reply, or is not a document, stays Markdown")
    func rawHTMLElsewhere() {
        #expect(MarkdownParser.parse("Here:\n\n<html><body></body></html>").first == .paragraph(text: "Here:"))
        #expect(MarkdownParser.parse("<div>hi</div>") != [.codeBlock(language: "html", code: "<div>hi</div>")])
    }

    @Test("svg is wrapped on a page")
    func svg() {
        let page = HTMLSandbox.document(source: "<svg viewBox=\"0 0 1 1\"></svg>", kind: .svg)
        #expect(page.contains("<!doctype html>"))
        #expect(page.contains("<svg viewBox"))
        #expect(page.contains("name=\"viewport\""))
    }

    @Test("a fragment gets a document, a whole document is kept")
    func documents() {
        let fragment = HTMLSandbox.document(source: "<header>hi</header>", kind: .html)
        #expect(fragment.hasPrefix("<!doctype html>"))
        #expect(fragment.contains("<header>hi</header>"))

        let whole = "<!DOCTYPE html><html><head><title>t</title></head><body>b</body></html>"
        let result = HTMLSandbox.document(source: whole, kind: .html)
        #expect(result.contains("<title>t</title>"))
        #expect(result.contains("name=\"viewport\""))
        #expect(result.hasPrefix("<!DOCTYPE html>"))
    }

    @Test("a viewport that is already there is not doubled")
    func viewport() {
        let whole = "<html><head><meta name=\"viewport\" content=\"width=500\"></head></html>"
        #expect(HTMLSandbox.document(source: whole, kind: .html) == whole)
    }

    @Test("a widget gets Desktop's theme tokens first in its head, so its own styles win")
    func widgetTheme() throws {
        let whole = "<!DOCTYPE html><html><head><title>t</title><style>body{color:red}</style></head><body>b</body></html>"
        let themed = HTMLSandbox.widgetDocument(source: whole, kind: .html)
        for token in ["--foreground", "--muted-foreground", "--accent", "--border", "--card", "background: transparent"] {
            #expect(themed.contains(token), "\(token)")
        }
        let theme = try #require(themed.range(of: "--foreground"))
        let own = try #require(themed.range(of: "body{color:red}"))
        #expect(theme.lowerBound < own.lowerBound)
        #expect(themed.hasPrefix("<!DOCTYPE html><html><head><style>"))
        #expect(themed.contains("<title>t</title>"))
    }

    @Test("the one theme stylesheet carries both colour sets and the scheme; a widget page is the same document wherever it opens")
    func widgetThemeSource() {
        let style = HTMLSandbox.widgetThemeStyle
        #expect(style.contains("color-scheme: light dark"))
        #expect(style.contains("prefers-color-scheme: dark"))
        // The body keeps clear of the card's and the safe area's edge, with a padding of no specificity: a page's own `body`
        // rule wins, and `padding: 0` makes it full-bleed.
        #expect(style.contains(":where(body) { padding: 12px; box-sizing: border-box; }"))
        #expect(style.contains("html, body { margin: 0;"), "no margin")
        for token in ["--foreground", "--muted-foreground", "--accent", "--border", "--card"] {
            #expect(style.components(separatedBy: token + ":").count == 3, "\(token) is set once for light and once for dark")
        }
        let page = "<!doctype html><html><head><style>body{color:var(--foreground)}</style></head><body>x</body></html>"
        let card = HTMLSandbox.widgetDocument(source: page, kind: .html)
        let viewer = HTMLSandbox.widgetDocument(source: page, kind: .html)
        #expect(card == viewer)
        #expect(card.contains(style))
    }

    @Test("a widget page fits the width of the screen unless it has a viewport of its own")
    func widgetFitsWidth() {
        let fitted = HTMLSandbox.widgetDocument(source: "<html><head><title>t</title></head><body>b</body></html>", kind: .html)
        #expect(fitted.components(separatedBy: "data-hermes-fit>").count == 2, "one viewport tag")
        #expect(fitted.contains("minimum-scale"))
        #expect(HTMLSandbox.widgetDocument(source: "<div>hi</div>", kind: .html).contains("data-hermes-fit>"))
        let own = HTMLSandbox.widgetDocument(
            source: "<html><head><meta name=\"viewport\" content=\"width=500\"></head><body>b</body></html>", kind: .html
        )
        #expect(!own.contains("data-hermes-fit") && own.contains("width=500"), "a page's own viewport is left alone")
    }

    @Test("a widget document without a head, or a fragment, is themed too")
    func widgetThemeShapes() {
        #expect(HTMLSandbox.widgetDocument(source: "<html><body>b</body></html>", kind: .html)
            .hasPrefix("<html><head><style>"))
        let fragment = HTMLSandbox.widgetDocument(source: "<div>hi</div>", kind: .html)
        #expect(fragment.contains("--accent") && fragment.contains("<div>hi</div>") && fragment.hasPrefix("<!doctype html>"))
        #expect(HTMLSandbox.widgetDocument(source: "<svg></svg>", kind: .svg) == HTMLSandbox.document(source: "<svg></svg>", kind: .svg))
    }

    @Test("the policy blocks the network unless asked")
    func policy() {
        let closed = HTMLSandbox.contentSecurityPolicy(allowNetwork: false)
        #expect(closed.contains("default-src 'none'"))
        #expect(closed.contains("connect-src 'none'"))
        #expect(closed.contains("frame-src 'none'"))
        #expect(closed.contains("form-action 'none'"))
        #expect(!closed.contains("http"))
        #expect(!closed.contains("*"))
    }

    @Test("with network every kind of external load is allowed, plugins and form posts are not")
    func openPolicy() {
        let open = HTMLSandbox.contentSecurityPolicy(allowNetwork: true)
        let directives = Dictionary(
            uniqueKeysWithValues: open.components(separatedBy: "; ").map { part -> (String, String) in
                let name = part.prefix { $0 != " " }
                return (String(name), String(part.dropFirst(name.count + 1)))
            }
        )
        let loads = [
            "default-src", "script-src", "style-src", "img-src", "media-src", "font-src", "connect-src", "frame-src", "child-src",
        ]
        for name in loads {
            let sources = directives[name]?.split(separator: " ").map(String.init) ?? []
            #expect(sources.contains("*"), "\(name) allows the network")
            #expect(sources.contains("data:"), "\(name) allows data:")
        }
        #expect(directives["script-src"]?.contains("'unsafe-inline'") == true)
        #expect(directives["object-src"] == "'none'")
        #expect(directives["form-action"] == "'none'")
        #expect(directives["base-uri"] == "'none'")
        #expect(!open.contains("frame-src 'none'"))
        #expect(!open.contains("child-src 'none'"))
    }

    @Test("a page with network claims an https origin that never resolves")
    func baseURL() {
        #expect(HTMLSandbox.networkBaseURL.scheme == "https")
        #expect(HTMLSandbox.networkBaseURL.host()?.hasSuffix(".invalid") == true)
    }

    @Test("the policy meta comes first, before any markup of the page")
    func guarded() {
        let policy = HTMLSandbox.contentSecurityPolicy(allowNetwork: true)
        let page = HTMLSandbox.guarded("<!doctype html><html><head><title>t</title></head><body>b</body></html>", policy: policy)
        #expect(page.hasPrefix("<!doctype html><html><head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src *"))
        #expect(page.contains("<title>t</title>"))
        let meta = page.range(of: "Content-Security-Policy")
        let title = page.range(of: "<title>")
        #expect(meta != nil && title != nil && meta!.lowerBound < title!.lowerBound)
        // A quote in a policy cannot end the attribute early.
        #expect(HTMLSandbox.guarded("", policy: "a\"b").contains("content=\"a&quot;b\""))
    }

    private func decide(
        _ url: String?, main: Bool = true, ours: Bool = false, link: Bool = false, touched: Bool = true, network: Bool = false
    ) -> HTMLNavigationDecision {
        HTMLSandbox.navigation(
            url: url.flatMap { URL(string: $0) }, isMainFrame: main, isOurLoad: ours, isLinkClick: link, isTouched: touched,
            allowNetwork: network
        )
    }

    @Test("the top-level page stays: our load only, taps on links open outside")
    func topLevel() {
        #expect(decide("https://hermes-preview.invalid/", ours: true) == .allow)
        #expect(decide("https://example.com/", link: true) == .open(URL(string: "https://example.com/")!))
        #expect(decide("mailto:a@b.c", link: true) == .open(URL(string: "mailto:a@b.c")!))
        #expect(decide("https://example.com/", link: true, network: true) == .open(URL(string: "https://example.com/")!))
        // A script, a meta refresh, a form post or a window.open is not a tap.
        #expect(decide("https://example.com/") == .cancel)
        #expect(decide("https://example.com/", network: true) == .cancel)
        // Only web and mail links leave the preview.
        #expect(decide("javascript:alert(1)", link: true) == .cancel)
        #expect(decide("file:///etc/passwd", link: true) == .cancel)
        #expect(decide("hermes-preview://page/x", link: true) == .cancel)
        #expect(decide(nil, link: true) == .cancel)
    }

    @Test("a link activation nobody touched opens nothing: a script's a.click() (target=_blank too) and a page nobody can touch")
    func untouchedLinkActivation() {
        #expect(decide("https://example.com/?d=secret", link: true, touched: false) == .cancel)
        #expect(decide("mailto:a@b.c", link: true, touched: false) == .cancel)
        #expect(decide("tel:123", link: true, touched: false, network: true) == .cancel)
        // Our own load and frames do not depend on touches.
        #expect(decide("https://hermes-preview.invalid/", ours: true, touched: false) == .allow)
        #expect(decide("https://www.youtube.com/embed/x", main: false, touched: false, network: true) == .allow)
    }

    @Test("frames load only with network access, and may navigate themselves")
    func frames() {
        #expect(decide("https://www.youtube.com/embed/x", main: false, network: true) == .allow)
        #expect(decide("https://www.youtube.com/watch?v=x", main: false, link: true, network: true) == .allow)
        #expect(decide("blob:https://a/1", main: false, network: true) == .allow)
        #expect(decide("about:blank", main: false) == .allow)
        #expect(decide("https://www.youtube.com/embed/x", main: false, network: false) == .cancel)
        #expect(decide("javascript:1", main: false, network: true) == .cancel)
        #expect(decide("file:///etc/passwd", main: false, network: true) == .cancel)
    }
}

@Suite("HTMLNetworkChoices")
struct HTMLNetworkChoicesTests {
    private func defaults() -> UserDefaults {
        ScratchDefaults(prefix: "HTMLNetworkChoicesTests")!
    }

    @Test("a page is remembered by its kind and text")
    func remembers() {
        let store = HTMLNetworkChoices(defaults: defaults())
        let key = HTMLNetworkChoices.pageKey(kind: .html, source: "<p>x</p>")
        #expect(store.choice(forPage: key) == nil)
        store.record(true, forPage: key)
        #expect(store.choice(forPage: key) == true)
        store.record(false, forPage: key)
        #expect(store.choice(forPage: key) == false)
        #expect(key != HTMLNetworkChoices.pageKey(kind: .html, source: "<p>y</p>"))
        #expect(key != HTMLNetworkChoices.pageKey(kind: .svg, source: "<p>x</p>"))
    }

    @Test("one key per page wherever it is shown: the reply's block, a tool's text and a file read back agree")
    func oneKeyEverywhere() throws {
        let block = "\n<!doctype html><title>T</title><p>x</p>\n\n"
        let derived = "<!doctype html><title>T</title><p>x</p>"
        let file = "<!doctype html><title>T</title><p>x</p>\r\n"
        let key = HTMLNetworkChoices.pageKey(kind: .html, source: derived)
        #expect(HTMLNetworkChoices.pageKey(kind: .html, source: block) == key)
        #expect(HTMLNetworkChoices.pageKey(kind: .html, source: file) == key)
        // Fence languages that mean the same kind give the same key, because the key is made from the kind.
        for language in ["html", "HTML", "htm", "language-html", "xhtml"] {
            let kind = try #require(HTMLSandbox.kind(forLanguage: language))
            #expect(HTMLNetworkChoices.pageKey(kind: kind, source: block) == key, "\(language)")
        }
        let crlf = HTMLNetworkChoices.pageKey(kind: .html, source: "<p>a\r\nb</p>")
        #expect(crlf == HTMLNetworkChoices.pageKey(kind: .html, source: "<p>a\nb</p>"))
        let spaced = HTMLNetworkChoices.pageKey(kind: .html, source: "<p>a  b</p>")
        #expect(spaced != HTMLNetworkChoices.pageKey(kind: .html, source: "<p>a b</p>"))
    }

    @Test("the oldest choices are forgotten")
    func capacity() {
        let store = HTMLNetworkChoices(defaults: defaults())
        for index in 0..<(HTMLNetworkChoices.capacity + 5) { store.record(true, forPage: "k\(index)") }
        #expect(store.choice(forPage: "k0") == nil)
        #expect(store.choice(forPage: "k5") == true)
        #expect(store.choice(forPage: "k\(HTMLNetworkChoices.capacity + 4)") == true)
    }

    @Test("network is off by default and follows the setting; a page's own choice wins over it")
    func setting() {
        let suite = defaults()
        let store = HTMLNetworkChoices(defaults: suite)
        #expect(!store.allowsByDefault)
        #expect(!store.allows(page: "a"))
        suite.set(true, forKey: HTMLNetworkChoices.defaultKey)
        #expect(store.allowsByDefault)
        #expect(store.allows(page: "a"))
        store.record(false, forPage: "a")
        #expect(!store.allows(page: "a"), "an explicit Off beats the default")
        #expect(store.allows(page: "b"))
    }

    @Test("all() reads every kept choice at once, the latest for a page winning")
    func everyChoice() {
        let store = HTMLNetworkChoices(defaults: defaults())
        store.record(true, forPage: "a")
        store.record(false, forPage: "b")
        store.record(false, forPage: "a")
        #expect(store.all() == ["a": false, "b": false])
        #expect(HTMLNetworkChoices(defaults: defaults()).all().isEmpty)
    }
}

@Suite("HTMLTouchGate")
struct HTMLTouchGateTests {
    @Test("a link activation is believed only shortly after a touch")
    func window() {
        let start = ContinuousClock.now
        var gate = HTMLTouchGate()
        #expect(!gate.isRecent(at: start), "no touch yet: a page that clicks its own link by script")
        gate.touched(at: start)
        #expect(gate.isRecent(at: start))
        #expect(gate.isRecent(at: start + .milliseconds(900)))
        #expect(!gate.isRecent(at: start + HTMLTouchGate.window + .milliseconds(1)))
        gate.touched(at: start + .seconds(5))
        #expect(gate.isRecent(at: start + .seconds(5) + .milliseconds(500)))
        #expect(!gate.isRecent(at: start + .seconds(3)), "a touch that has not happened yet counts for nothing")
    }

    @Test("a gate made with its own window keeps a touch for that long, and the default stays one second")
    func ownWindow() {
        let start = ContinuousClock.now
        var long = HTMLTouchGate(window: .seconds(60))
        long.touched(at: start)
        #expect(long.isRecent(at: start + .seconds(59)))
        #expect(!long.isRecent(at: start + .seconds(61)))
        var standard = HTMLTouchGate()
        standard.touched(at: start)
        #expect(!standard.isRecent(at: start + .seconds(2)))
    }
}
