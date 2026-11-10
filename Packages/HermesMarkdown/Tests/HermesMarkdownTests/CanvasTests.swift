import Foundation
import Observation
import Synchronization
import Testing
@testable import HermesMarkdown
@testable import HermesMarkdownUI

@Suite("Canvas titles")
struct CanvasTitleTests {
    @Test("the <title> names the page")
    func title() {
        let page = "<!doctype html><html><head><title>Pizza  prices\n in 2026</title></head><body><h1>Other</h1></body></html>"
        #expect(HTMLSandbox.title(of: page, kind: .html) == "Pizza prices in 2026")
    }

    @Test("without a <title> the first heading, of any level, names it")
    func heading() {
        #expect(HTMLSandbox.title(of: "<body><h2>Overview</h2><h1>Later</h1></body>", kind: .html) == "Overview")
        #expect(HTMLSandbox.title(of: "<div><H3 class=\"x\">Loud <em>heading</em></H3></div>", kind: .html) == "Loud heading")
        #expect(HTMLSandbox.title(of: "<p>no name</p><section><h6>Deep</h6></section>", kind: .html) == "Deep")
    }

    @Test("an empty title falls through to the heading; markup and entities are cleaned; long names are cut")
    func cleaning() {
        #expect(HTMLSandbox.title(of: "<title> </title><h1>Real</h1>", kind: .html) == "Real")
        #expect(HTMLSandbox.title(of: "<h1><img src=x></h1><h2>Second</h2>", kind: .html) == "Second")
        let entities = "<title>Tom &amp; Jerry &#8212; &quot;1&quot; &#x41;</title>"
        #expect(HTMLSandbox.title(of: entities, kind: .html) == "Tom & Jerry — \"1\" A")
        #expect(HTMLSandbox.title(of: "<title>&bogus; & more</title>", kind: .html) == "&bogus; & more")
        #expect(HTMLSandbox.title(of: "<title>\(String(repeating: "x", count: 200))</title>", kind: .html)?.count == 80)
        #expect(HTMLSandbox.title(of: "<titlebar>nope</titlebar><p>x</p>", kind: .html) == nil)
    }

    @Test("an svg is named by its <title> only; an unnamed page gets a fallback")
    func svg() {
        #expect(HTMLSandbox.title(of: "<svg><title>Logo</title><circle r=\"1\"/></svg>", kind: .svg) == "Logo")
        #expect(HTMLSandbox.title(of: "<svg><h1>not a heading</h1></svg>", kind: .svg) == nil)
        #expect(HTMLSandbox.displayTitle(of: "<svg/>", kind: .svg) == "Untitled drawing")
        #expect(HTMLSandbox.displayTitle(of: "<p>x</p>", kind: .html) == "Untitled page")
        #expect(HTMLSandbox.displayTitle(of: "<h1>Hi</h1>", kind: .html) == "Hi")
    }

    @Test("only the start of a page is searched")
    func limit() {
        let late = String(repeating: "<p>filler</p>", count: 4000) + "<h1>Too late</h1>"
        #expect(HTMLSandbox.title(of: late, kind: .html) == nil)
        let early = "<h1>Early</h1>" + String(repeating: "<p>filler</p>", count: 4000)
        #expect(HTMLSandbox.title(of: early, kind: .html) == "Early")
    }
}

@Suite("Canvas documents")
struct CanvasDocumentTests {
    @Test("a page on its own is a canvas of one version, titled from its markup")
    func single() {
        let document = CanvasDocument.single(kind: .html, source: "<h1>Hello</h1>\n")
        #expect(document.title == "Hello")
        #expect(document.versions.count == 1)
        #expect(document.index(ofSource: "<h1>Hello</h1>") == 0)
    }

    @Test("the version of a source is found by the page key, else the newest is shown")
    func indexOfSource() {
        let versions = ["<h1>A</h1>", "<h1>A</h1><p>2</p>", "<h1>A</h1><p>3</p>"].enumerated().map {
            CanvasVersion(id: "v\($0.offset)", source: $0.element)
        }
        let document = CanvasDocument(id: "c", kind: .html, title: "A", versions: versions)
        #expect(document.index(ofSource: "\n<h1>A</h1>\n") == 0)
        #expect(document.index(ofSource: "<h1>A</h1><p>2</p>") == 1)
        #expect(document.index(ofSource: "<h1>unknown</h1>") == 2)
    }
}

@MainActor
@Suite("CanvasNetworkState")
struct CanvasNetworkStateTests {
    private func defaults() -> UserDefaults {
        ScratchDefaults(prefix: "CanvasNetworkStateTests")!
    }

    @Test("one choice is seen under every spelling of the page: inline block, full screen, Artifacts, a thumbnail")
    func oneSourceOfTruth() {
        let state = CanvasNetworkState(defaults: defaults())
        let inline = HTMLNetworkChoices.pageKey(kind: .html, source: "\n<h1>Hi</h1>\n")
        let artifacts = HTMLNetworkChoices.pageKey(kind: .html, source: "<h1>Hi</h1>")
        let file = HTMLNetworkChoices.pageKey(kind: .html, source: "<h1>Hi</h1>\r\n")
        #expect(!state.allows(inline))
        state.set(true, for: inline)
        #expect(state.allows(artifacts))
        #expect(state.allows(file))
        state.set(false, for: file)
        #expect(!state.allows(inline))
        #expect(!state.allows(artifacts))
    }

    @Test("a page with no choice follows the Settings default; views that read it are told when the setting changes")
    func followsSetting() async {
        let suite = defaults()
        let state = CanvasNetworkState(defaults: suite)
        #expect(!state.allows("page"))
        let changed = ChangeFlag()
        withObservationTracking { _ = state.allows("page") } onChange: { changed.value = true }
        suite.set(true, forKey: HTMLNetworkChoices.defaultKey)
        // The change reaches the state through the defaults notification.
        for _ in 0..<100 where !changed.value { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(changed.value)
        #expect(state.allows("page"))
        #expect(!state.hasChoice("page"))
        state.set(false, for: "page")
        #expect(!state.allows("page"))
        #expect(state.hasChoice("page"))
    }

    @Test("a change made in one place redraws the views that read the page's state")
    func publishes() {
        let state = CanvasNetworkState(defaults: defaults())
        let changed = ChangeFlag()
        withObservationTracking { _ = state.allows("a") } onChange: { changed.value = true }
        state.set(true, for: "a")
        #expect(changed.value)
    }

    @Test("choices are answered from memory, survive a new state and forget the oldest like the stored list")
    func rememberedChoices() {
        let suite = defaults()
        let state = CanvasNetworkState(defaults: suite)
        state.set(true, for: "first")
        for index in 0..<HTMLNetworkChoices.capacity { state.set(index.isMultiple(of: 2), for: "page\(index)") }
        #expect(!state.hasChoice("first"), "the oldest was forgotten")
        #expect(state.allows("page0") && !state.allows("page1") && state.hasChoice("page1"))
        // Answers come from memory: the stored list is not read per question.
        suite.removeObject(forKey: HTMLNetworkChoices.storageKey)
        #expect(state.allows("page0"))
        // A fresh state starts from what is stored.
        state.set(true, for: "kept")
        let reborn = CanvasNetworkState(defaults: suite)
        #expect(reborn.allows("kept") && reborn.hasChoice("kept"))
    }
}

private final class ChangeFlag: Sendable {
    private let state = Mutex(false)

    var value: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

@MainActor
@Suite("Canvas card facts")
struct PageFactsTests {
    @Test("the name and the key are worked out once per text, however often the card is redrawn")
    func oncePerText() {
        let facts = PageFacts()
        let page = "<title>Pizza</title><p>x</p>"
        for _ in 0..<50 {
            #expect(facts.title(of: page, kind: .html, writing: false) == "Pizza")
            #expect(facts.key(kind: .html, source: page) == HTMLNetworkChoices.pageKey(kind: .html, source: page))
        }
        #expect(facts.titleScans == 1 && facts.keyHashes == 1)
        let other = page + "<p>more</p>"
        #expect(facts.title(of: other, kind: .html, writing: false) == "Pizza")
        #expect(facts.titleScans == 2)
    }

    @Test("while the page is written a name once found stays, and the settled page is read once more")
    func writing() {
        let facts = PageFacts()
        var text = "<title>Pizza</title>"
        #expect(facts.title(of: text, kind: .html, writing: true) == "Pizza")
        for index in 0..<100 {
            text += "<p>\(index)</p>"
            #expect(facts.title(of: text, kind: .html, writing: true) == "Pizza")
        }
        #expect(facts.titleScans == 1, "deltas did not rescan")
        #expect(facts.title(of: text, kind: .html, writing: false) == "Pizza")
        #expect(facts.titleScans == 2)
    }
}
