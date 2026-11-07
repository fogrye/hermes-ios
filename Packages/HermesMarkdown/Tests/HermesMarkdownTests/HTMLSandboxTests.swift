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
        let open = HTMLSandbox.contentSecurityPolicy(allowNetwork: true)
        #expect(open.contains("default-src *"))
        #expect(open.contains("frame-src 'none'"))
    }
}
