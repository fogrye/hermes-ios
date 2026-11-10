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

    // MARK: Links

    private final class Opened {
        var urls: [URL] = []
        var finished = false
    }

    /// A page with two links that a script clicks as soon as it runs.
    private static let clicking = """
    <a id="a" href="https://example.com/?d=secret">link</a>
    <a id="b" href="https://example.com/blank" target="_blank">blank</a>
    <script>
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
        _ = await eventually(timeout: .seconds(10)) { opened.finished }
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

    @Test("a link the reader's finger activates opens, once, in the viewer")
    func touchedLinkOpens() async throws {
        let controller = CanvasWebController()
        controller.isInteractive = true
        let opened = Opened()
        controller.openLink = { opened.urls.append($0) }
        controller.onFinished = { opened.finished = true }
        let web = try #require(controller.web as? CanvasWKWebView)
        let window = try scratchWindow()
        web.frame = window.bounds
        window.addSubview(web)
        window.isHidden = false
        controller.load(
            html: HTMLSandbox.document(source: "<a id=\"a\" href=\"https://example.com/x\">link</a>", kind: .html),
            allowsNetwork: false
        )
        _ = await eventually(timeout: .seconds(10)) { opened.finished }
        // A touch on the page, then the page's own activation of the link (what a tap becomes inside WebKit).
        web.onTouch()
        _ = try? await web.evaluateJavaScript("document.getElementById('a').click()")
        _ = await eventually(timeout: .seconds(5)) { !opened.urls.isEmpty }
        await settle(300)
        #expect(opened.urls == [URL(string: "https://example.com/x")!])
        web.removeFromSuperview()
        controller.tearDown()
    }
}
