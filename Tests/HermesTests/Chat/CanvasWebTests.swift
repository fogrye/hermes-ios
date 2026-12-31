import HermesMarkdown
import SwiftUI
import Testing
import UIKit
import WebKit

@testable import HermesMarkdownUI

/// The canvas web view under the app's own rules: a card or viewer that goes frees its web controller (and the page it
/// holds), and a page cannot open links by itself.
@MainActor
@Suite("Canvas web view", .serialized)
struct CanvasWebTests {
    private static let page = "<h1>Hi</h1><p>text</p>"

    private func host(_ root: some View) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 400)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        return window
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func settle(_ milliseconds: Int = 400) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    // MARK: Lifetime

    @Test("a page view that goes frees its controller: the controller does not keep itself alive through its closures")
    func pageViewFreesItsController() async throws {
        weak var weakController: CanvasWebController?
        var window: UIWindow? = try {
            let controller = CanvasWebController()
            weakController = controller
            return try self.host(
                CanvasPageView(source: Self.page, kind: .html, controller: controller, interactive: true)
            )
        }()
        await settle()
        #expect(weakController != nil, "the web view is shown by the controller")
        close(try #require(window))
        window = nil
        #expect(await eventually(timeout: .seconds(5)) { weakController == nil }, "the controller was kept alive")
    }

    @Test("a card that goes frees its controller")
    func cardFreesItsController() async throws {
        weak var weakController: CanvasWebController?
        var window: UIWindow? = try {
            let controller = CanvasWebController()
            weakController = controller
            return try self.host(
                CanvasCard(source: Self.page, kind: .html, style: .message, controller: controller).padding()
            )
        }()
        await settle(700)
        #expect(weakController != nil)
        close(try #require(window))
        window = nil
        #expect(await eventually(timeout: .seconds(5)) { weakController == nil }, "the card's controller was kept alive")
    }

    @Test("tearing down lets go of what the view handed the controller, and of the page")
    func tearDownClearsItsReferences() async {
        final class Marker {}
        weak var weakMarker: Marker?
        let controller = CanvasWebController()
        do {
            let marker = Marker()
            weakMarker = marker
            controller.openLink = { _ in _ = marker }
            controller.onBlocked = { _ in _ = marker }
            controller.onFinished = { _ = marker }
        }
        _ = controller.web
        controller.load(html: "<p>page</p>", allowsNetwork: false)
        #expect(weakMarker != nil)
        controller.tearDown()
        #expect(weakMarker == nil, "the closures outlive the view")
    }

    // MARK: Theme

    /// What a `::preview` page computes from the theme: its tokens, font, background and colour scheme.
    private func computedTheme(_ controller: CanvasWebController) async throws -> String {
        let script = """
        (function () {
          var root = getComputedStyle(document.documentElement);
          var body = getComputedStyle(document.body);
          var names = ['--foreground', '--muted-foreground', '--accent', '--border', '--card'];
          var tokens = names.map(function (n) { return n + '=' + root.getPropertyValue(n).trim(); });
          return tokens.join(';') + ';font=' + body.fontFamily + ';bg=' + body.backgroundColor + ';scheme=' + root.colorScheme;
        })()
        """
        let result = try await controller.web.evaluateJavaScript(script)
        return result as? String ?? ""
    }

    /// The theme once the page has finished loading and its tokens are computed (never a fixed wait: a loaded simulator
    /// finishes a page late, and a read before that is an empty answer, not a wrong one).
    private func settledTheme(_ controller: CanvasWebController, finished: Opened) async throws -> String {
        _ = await eventually(timeout: .seconds(30)) { finished.finished }
        let deadline = ContinuousClock.now + .seconds(30)
        var theme = try await computedTheme(controller)
        while !theme.contains("--accent=#"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            theme = try await computedTheme(controller)
        }
        return theme
    }

    @Test("a ::preview page gets the same tokens, font and colour scheme in the card as in the full-screen viewer")
    func cardAndViewerShareTheTheme() async throws {
        let page = "<!doctype html><html><head><style>body{font-family:inherit;color:var(--foreground)}</style></head><body>x</body></html>"
        #expect(
            CanvasPageView.html(source: page, kind: .html, themed: true) == HTMLSandbox.widgetDocument(source: page, kind: .html)
        )
        #expect(CanvasPageView.html(source: page, kind: .html, themed: false) == HTMLSandbox.document(source: page, kind: .html))

        let cardController = CanvasWebController()
        let viewerController = CanvasWebController()
        let cardLoaded = Opened()
        let viewerLoaded = Opened()
        cardController.onFinished = { cardLoaded.finished = true }
        viewerController.onFinished = { viewerLoaded.finished = true }
        let card = try host(
            CanvasPageView(source: page, kind: .html, controller: cardController, interactive: false, themed: true)
        )
        let viewer = try host(
            CanvasPageView(source: page, kind: .html, controller: viewerController, interactive: true, underneath: .bottom, themed: true)
        )
        let cardTheme = try await settledTheme(cardController, finished: cardLoaded)
        let viewerTheme = try await settledTheme(viewerController, finished: viewerLoaded)
        #expect(cardTheme.contains("--accent=#007aff") || cardTheme.contains("--accent=#0a84ff"), "\(cardTheme)")
        #expect(cardTheme.contains("bg=rgba(0, 0, 0, 0)"), "transparent page: \(cardTheme)")
        #expect(cardTheme.contains("scheme=light dark"), "\(cardTheme)")
        #expect(cardTheme == viewerTheme, "card \(cardTheme) / viewer \(viewerTheme)")
        close(card)
        close(viewer)
        cardController.tearDown()
        viewerController.tearDown()
    }

    // MARK: Links

    private final class Opened {
        var urls: [URL] = []
        var finished = false
    }

    /// A page with two links that a script clicks as soon as it runs, after a click that a label passes on to its control
    /// (no script-made click may count as the reader's).
    private static let clicking = """
    <a id="a" href="https://example.com/?d=secret">link</a>
    <a id="b" href="https://example.com/blank" target="_blank">blank</a>
    <label id="l"><input type="checkbox">label</label>
    <script>
      document.getElementById('l').click();
      document.querySelector('a').click();
      document.getElementById('b').click();
    </script>
    """

    private func scratchWindow() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 400)
        return window
    }

    private func load(_ controller: CanvasWebController, _ opened: Opened, network: Bool = false) async throws {
        controller.openLink = { opened.urls.append($0) }
        controller.onFinished = { opened.finished = true }
        let web = controller.web
        let window = try scratchWindow()
        web.frame = window.bounds
        window.addSubview(web)
        window.isHidden = false
        controller.load(html: HTMLSandbox.document(source: Self.clicking, kind: .html), allowsNetwork: network)
        // The first page starts WebKit's processes, which took over 10 s on a freshly downloaded iOS 26.5 runtime.
        _ = await eventually(timeout: .seconds(60)) { opened.finished }
        await settle(600)
        web.removeFromSuperview()
        window.isHidden = true
    }

    @Test("a script that clicks a link (also one with target=_blank) opens nothing in the card's non-interactive page")
    func cardPageOpensNothing() async throws {
        let controller = CanvasWebController()
        let opened = Opened()
        try await load(controller, opened)
        #expect(opened.finished)
        #expect(opened.urls.isEmpty, "opened \(opened.urls)")
        controller.tearDown()
    }

    @Test("nor in the viewer, where no finger has touched the page; with network on either")
    func viewerWithoutTouchOpensNothing() async throws {
        for network in [false, true] {
            let controller = CanvasWebController()
            controller.isInteractive = true
            let opened = Opened()
            try await load(controller, opened, network: network)
            #expect(opened.finished)
            #expect(opened.urls.isEmpty, "network \(network): opened \(opened.urls)")
            controller.tearDown()
        }
    }

    private static let linkAddress = URL(string: "https://example.com/x")!

    private static let clickLink = "document.getElementById('a').click()"

    /// A viewer with one link, loaded, and a window that holds it.
    private func linkViewer(_ opened: Opened) async throws -> (CanvasWebController, CanvasWKWebView, UIWindow) {
        let controller = CanvasWebController()
        controller.isInteractive = true
        controller.openLink = { opened.urls.append($0) }
        controller.onFinished = { opened.finished = true }
        let web = try #require(controller.web as? CanvasWKWebView)
        let window = try scratchWindow()
        web.frame = window.bounds
        window.addSubview(web)
        window.isHidden = false
        controller.load(
            html: HTMLSandbox.document(source: "<a id=\"a\" href=\"\(Self.linkAddress)\">link</a>", kind: .html),
            allowsNetwork: false
        )
        _ = await eventually(timeout: .seconds(60)) { opened.finished }
        try #require(opened.finished)
        return (controller, web, window)
    }

    @Test("a link the reader's finger activates opens, once, in the viewer")
    func touchedLinkOpens() async throws {
        let opened = Opened()
        let (controller, web, window) = try await linkViewer(opened)
        // The finger stays on the page until the link opened: how long WebKit takes to answer a script's click on a loaded
        // machine is not what is tested here.
        let finger = Task {
            while !Task.isCancelled {
                web.onTouch()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let clicked = ContinuousClock.now
        // The page's own activation of the link (what a tap becomes inside WebKit).
        _ = try? await web.evaluateJavaScript(Self.clickLink)
        _ = await eventually(timeout: .seconds(30)) { !opened.urls.isEmpty }
        print("canvas link: \(ContinuousClock.now - clicked) from the click to the app")
        finger.cancel()
        await settle(300)
        #expect(opened.urls == [Self.linkAddress])
        window.isHidden = true
        controller.tearDown()
    }

    @Test("a click the page handles long after the finger left still opens its link; a script's click never counts as one")
    func lateClickOpensAndScriptClickDoesNot() async throws {
        let opened = Opened()
        let (controller, web, window) = try await linkViewer(opened)
        // A tap on a page that was busy: the touch is old by the time the click is handled.
        web.onTouch()
        try await Task.sleep(for: HTMLTouchGate.window + .milliseconds(200))
        _ = try? await web.evaluateJavaScript(Self.clickLink)
        await settle(600)
        #expect(opened.urls.isEmpty, "a script's click opened \(opened.urls)")
        // What the click listener sends for a click made from real input (a test cannot make one).
        _ = try await web.evaluateJavaScript(
            "window.webkit.messageHandlers.\(CanvasWebController.clickMessage).postMessage(null); null",
            contentWorld: .world(name: "HermesPreviewPolicy")
        )
        _ = try? await web.evaluateJavaScript(Self.clickLink)
        #expect(await eventually { opened.urls == [Self.linkAddress] }, "opened \(opened.urls)")
        window.isHidden = true
        controller.tearDown()
    }
}
