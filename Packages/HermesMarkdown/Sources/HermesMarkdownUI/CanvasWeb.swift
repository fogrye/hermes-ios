#if canImport(UIKit)
import HermesMarkdown
import SwiftUI
import UIKit
import WebKit

/// The sandboxed web view of one page and the rules it runs under: no persistent data, JavaScript on, window opening off,
/// top-level navigation limited to its own page.
///
/// - No network: the page comes from `PreviewSchemeHandler` with the policy as a header.
/// - Network: the page is loaded with an `https` base URL (`HTMLSandbox.networkBaseURL`), so embedded players see a valid
///   origin and `Referer`; its policy travels as a leading `<meta>` (`HTMLSandbox.guarded`).
///
/// Inline media playback is on (a video plays in the page, not in a full-screen player) and element full screen works.
/// Playback still starts only from a tap, so a reply never makes a sound by itself.
///
/// The view is made on first use, so owning a controller that is never shown costs nothing.
@MainActor
final class CanvasWebController: NSObject, WKNavigationDelegate {
    private var storage: WKWebView?
    private let handler = PreviewSchemeHandler()
    private let messages = BlockedMessageHandler()
    private var loaded: String?
    private var lastHTML = ""
    private var lastNetwork = false
    private var loads = 0
    private var allowsNetwork = false
    /// The URL of the page load we asked for and no navigation has claimed yet.
    private var expected: URL?
    private var blockedURIs: Set<String> = []
    private var touches = HTMLTouchGate()

    var openLink: (URL) -> Void = { _ in }
    /// The number of distinct external requests the page's policy refused so far (0 when the page (re)loads).
    var onBlocked: (Int) -> Void = { _ in }
    /// The page finished loading, or failed to.
    var onFinished: () -> Void = {}

    override init() {
        super.init()
        messages.onBlocked = { [weak self] uri in self?.receive(blocked: uri) }
        messages.onClick = { [weak self] in self?.touches.touched() }
    }

    /// Whether the reader can touch the page (the viewer); the picture of a page in a reply never opens a link.
    var isInteractive = false

    var web: WKWebView {
        if let storage { return storage }
        let web = makeWebView()
        storage = web
        return web
    }

    /// Shows `html`, once: asking again for the same page under the same network choice does nothing.
    func load(html: String, allowsNetwork: Bool) {
        self.allowsNetwork = allowsNetwork
        lastHTML = html
        lastNetwork = allowsNetwork
        let key = "\(allowsNetwork)|\(html)"
        guard loaded != key else { return }
        loaded = key
        start(html: html, allowsNetwork: allowsNetwork)
    }

    /// Loads the page again from its start.
    func reload() {
        loaded = "\(lastNetwork)|\(lastHTML)"
        start(html: lastHTML, allowsNetwork: lastNetwork)
    }

    private func start(html: String, allowsNetwork: Bool) {
        loads += 1
        let web = web
        if allowsNetwork {
            let policy = HTMLSandbox.contentSecurityPolicy(allowNetwork: true)
            expectLoad(of: HTMLSandbox.networkBaseURL)
            web.loadHTMLString(HTMLSandbox.guarded(html, policy: policy), baseURL: HTMLSandbox.networkBaseURL)
        } else if let url = URL(string: "\(PreviewSchemeHandler.scheme)://page/index.html?n=\(loads)") {
            handler.html = html
            handler.policy = HTMLSandbox.contentSecurityPolicy(allowNetwork: false)
            expectLoad(of: url)
            web.load(URLRequest(url: url))
        }
    }

    /// Lets go of the web view and of everything that could keep the controller or its page alive: the closures of the
    /// view that showed it (which hold that view and so the controller itself), the page's text and the web view's
    /// handlers. Called when the view goes; a controller is made again on first use of `web`.
    func tearDown() {
        openLink = { _ in }
        onBlocked = { _ in }
        onFinished = {}
        lastHTML = ""
        handler.html = ""
        messages.onBlocked = { _ in }
        expected = nil
        blockedURIs = []
        loaded = nil
        guard let web = storage else { return }
        web.stopLoading()
        web.configuration.userContentController.removeAllUserScripts()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.navigationDelegate = nil
        (web as? CanvasWKWebView)?.onTouch = {}
        storage = nil
    }

    /// The whole page as one PDF (not only what is on screen).
    func pdf() async throws -> Data {
        let web = web
        let configuration = WKPDFConfiguration()
        let size = web.scrollView.contentSize
        if size.width > 0, size.height > 0 { configuration.rect = CGRect(x: 0, y: 0, width: size.width, height: min(size.height, 20_000)) }
        return try await web.pdf(configuration: configuration)
    }

    // MARK: Web view

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.allowsInlineMediaPlayback = true
        configuration.setURLSchemeHandler(handler, forURLScheme: PreviewSchemeHandler.scheme)
        // Reports what the page's policy refused. A world of its own, so the page cannot see or fake the messages.
        let world = WKContentWorld.world(name: "HermesPreviewPolicy")
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.violationScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
        )
        configuration.userContentController.add(messages, contentWorld: world, name: "blocked")
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.clickScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
        )
        configuration.userContentController.add(messages, contentWorld: world, name: Self.clickMessage)
        let web = CanvasWKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.onTouch = { [weak self] in self?.touches.touched() }
        // A page is a page: in light appearance, on white unless it paints its own background, whatever the app looks like.
        // The web view itself is clear, so the colour under the page (the safe area, an overscroll) is the page's own.
        web.overrideUserInterfaceStyle = .light
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        return web
    }

    /// Posts the address of every request the page's policy blocks (`securitypolicyviolation`), network ones only.
    private static let violationScript = """
    (function () {
      document.addEventListener('securitypolicyviolation', function (e) {
        var uri = e.blockedURI || '';
        if (/^(https?|wss?):/i.test(uri)) { window.webkit.messageHandlers.blocked.postMessage(uri); }
      }, true);
    })();
    """

    nonisolated static let clickMessage = "clicked"

    /// Reports every click the reader made. A page that is busy handles a tap long after the finger left it, and its link
    /// navigation would be older than `HTMLTouchGate.window` by then; the report renews the touch when the click is handled.
    /// Only a click WebKit made from real input is `isTrusted`, so a script's `a.click()` reports nothing. Registered
    /// before the page's own listeners (which cannot stop it), in the capture and the bubble phase (a slow handler of the
    /// page runs between them).
    private static let clickScript = """
    (function () {
      function clicked(e) { if (e.isTrusted) window.webkit.messageHandlers.\(clickMessage).postMessage(null); }
      window.addEventListener('click', clicked, true);
      window.addEventListener('click', clicked, false);
    })();
    """

    // MARK: Navigation

    private func expectLoad(of url: URL) { expected = url }

    private func receive(blocked uri: String) {
        guard blockedURIs.insert(uri).inserted else { return }
        onBlocked(blockedURIs.count)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // A request with no target frame is a new window (`target=_blank`, `window.open`): not the preview.
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let url = navigationAction.request.url
        var isOurLoad = false
        if navigationAction.targetFrame?.isMainFrame == true, navigationAction.navigationType == .other,
           let url, url == expected {
            isOurLoad = true
            expected = nil
        }
        switch HTMLSandbox.navigation(
            url: url, isMainFrame: isMainFrame, isOurLoad: isOurLoad,
            isLinkClick: navigationAction.navigationType == .linkActivated,
            isTouched: isInteractive && touches.isRecent(), allowNetwork: allowsNetwork
        ) {
        case .allow: decisionHandler(.allow)
        case .cancel: decisionHandler(.cancel)
        case .open(let link):
            openLink(link)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        blockedURIs = []
        onBlocked(0)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinished() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { onFinished() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        onFinished()
    }
}

/// Serves the page under `hermes-preview://` with its Content-Security-Policy as a response header: the policy is
/// the loader's, so the markup cannot lift it. Used for pages without network access.
@MainActor
private final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "hermes-preview"
    var html = ""
    var policy = ""

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let headers = [
            "Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": policy, "Cache-Control": "no-store",
        ]
        guard let url = urlSchemeTask.request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
        else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(Data(html.utf8))
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// Hands script messages to the controller without the user content controller keeping the controller alive.
@MainActor
private final class BlockedMessageHandler: NSObject, WKScriptMessageHandler {
    var onBlocked: (String) -> Void = { _ in }
    var onClick: () -> Void = {}

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == CanvasWebController.clickMessage {
            onClick()
        } else if let uri = message.body as? String {
            onBlocked(uri)
        }
    }
}

/// Puts a controller's web view on screen. `interactive`: the page scrolls and takes touches (the viewer); otherwise it is a
/// picture of the page that the card around it handles taps for.
struct CanvasWebView: UIViewRepresentable {
    let controller: CanvasWebController
    let html: String
    let allowsNetwork: Bool
    let interactive: Bool
    /// A widget page follows the app's appearance; any other page is shown in light, on white.
    var themed = false
    let openLink: (URL) -> Void
    let onBlocked: (Int) -> Void

    final class Coordinator {
        let controller: CanvasWebController
        init(_ controller: CanvasWebController) { self.controller = controller }
    }

    func makeCoordinator() -> Coordinator { Coordinator(controller) }

    func makeUIView(context: Context) -> WKWebView { controller.web }

    func updateUIView(_ web: WKWebView, context: Context) {
        web.scrollView.isScrollEnabled = interactive
        web.overrideUserInterfaceStyle = themed ? .unspecified : .light
        web.isUserInteractionEnabled = interactive
        controller.isInteractive = interactive
        controller.openLink = openLink
        controller.onBlocked = onBlocked
        controller.load(html: html, allowsNetwork: allowsNetwork)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.controller.tearDown()
    }
}

/// A web view that lays its page out over its whole frame, safe areas included, and keeps the page's start and end clear of
/// them by padding the scrolled content instead. WebKit's own handling lays the page out inside the safe area and fills what is
/// left under the bars with a colour of its own (white), which shows as a strip next to a page with a background.
final class CanvasWKWebView: WKWebView {
    /// A finger touched the page: it started, moved, ended or was cancelled.
    var onTouch: () -> Void = {}

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        scrollView.contentInsetAdjustmentBehavior = .never
        addGestureRecognizer(TouchNoter { [weak self] in self?.onTouch() })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        let top = safeAreaInsets.top
        let moved = top - scrollView.contentInset.top
        scrollView.contentInset.top = top
        scrollView.contentInset.bottom = safeAreaInsets.bottom
        scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: safeAreaInsets.bottom, right: 0)
        // The page starts under the bar: keep the scroll position at the page's start (or where the reader is).
        if moved != 0 { scrollView.contentOffset.y -= moved }
    }
}

/// Notes that a finger is on a view without taking part: it never recognises anything, so it neither delays nor cancels a
/// touch for the page or its scroll view. What the web view reports as a link tap is only believed shortly after one.
private final class TouchNoter: UIGestureRecognizer {
    private let noted: () -> Void

    init(_ noted: @escaping () -> Void) {
        self.noted = noted
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { noted() }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { noted() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { noted() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { noted() }
}
#endif
