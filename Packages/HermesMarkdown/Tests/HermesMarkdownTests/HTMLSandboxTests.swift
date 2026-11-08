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
        _ url: String?, main: Bool = true, ours: Bool = false, link: Bool = false, network: Bool = false
    ) -> HTMLNavigationDecision {
        HTMLSandbox.navigation(
            url: url.flatMap { URL(string: $0) }, isMainFrame: main, isOurLoad: ours, isLinkClick: link, allowNetwork: network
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
        let suite = "HTMLNetworkChoicesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("a block is remembered by its language and source")
    func remembers() {
        let store = HTMLNetworkChoices(defaults: defaults())
        let key = HTMLNetworkChoices.blockKey(language: "html", source: "<p>x</p>")
        #expect(store.choice(forBlock: key) == nil)
        store.record(true, forBlock: key)
        #expect(store.choice(forBlock: key) == true)
        store.record(false, forBlock: key)
        #expect(store.choice(forBlock: key) == false)
        #expect(key == HTMLNetworkChoices.blockKey(language: "HTML", source: "<p>x</p>"))
        #expect(key != HTMLNetworkChoices.blockKey(language: "html", source: "<p>y</p>"))
        #expect(key != HTMLNetworkChoices.blockKey(language: "svg", source: "<p>x</p>"))
    }

    @Test("the oldest choices are forgotten")
    func capacity() {
        let store = HTMLNetworkChoices(defaults: defaults())
        for index in 0..<(HTMLNetworkChoices.capacity + 5) { store.record(true, forBlock: "k\(index)") }
        #expect(store.choice(forBlock: "k0") == nil)
        #expect(store.choice(forBlock: "k5") == true)
        #expect(store.choice(forBlock: "k\(HTMLNetworkChoices.capacity + 4)") == true)
    }

    @Test("network is off by default and follows the setting")
    func setting() {
        let suite = defaults()
        let store = HTMLNetworkChoices(defaults: suite)
        #expect(!store.allowsByDefault)
        suite.set(true, forKey: HTMLNetworkChoices.defaultKey)
        #expect(store.allowsByDefault)
    }
}
