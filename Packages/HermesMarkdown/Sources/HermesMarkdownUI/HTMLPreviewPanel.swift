import HermesMarkdown
import SwiftUI
#if canImport(UIKit)
import UIKit
import WebKit
#endif

/// The "Preview" side of an html or svg block: the page in a sandboxed web view, a fixed height (so nothing around it
/// moves when the page loads) with Expand, Full Screen and a per-block switch for network access.
///
/// Without network the page runs scripts but reaches nothing (see `HTMLSandbox.contentSecurityPolicy`); a small notice
/// over the page offers to allow it when the page tried. With network it may load scripts, styles, fonts, images,
/// media, frames (a YouTube embed) and `fetch` from the internet. Either way the page cannot navigate: links go to
/// the app's link opening.
/// While the text still streams the page reloads only after the source has stayed unchanged for a moment.
struct HTMLPreviewPanel: View {
    let source: String
    let kind: HTMLSandbox.Kind
    @Binding var expanded: Bool
    @Binding var fullScreen: Bool
    @Binding var allowsNetwork: Bool

    @Environment(\.markdownIsStreaming) private var isStreaming
    @State private var shown: String?

    static let collapsedHeight: CGFloat = 300
    static let expandedHeight: CGFloat = 560

    var body: some View {
        VStack(spacing: 0) {
            page(interactive: expanded)
                .frame(height: expanded ? Self.expandedHeight : Self.collapsedHeight)
                .clipped()
            Divider().opacity(0.6)
            controls
        }
        .task(id: source) {
            if isStreaming, shown != nil { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            shown = source
        }
        #if canImport(UIKit)
        .fullScreenCover(isPresented: $fullScreen) {
            HTMLFullScreenView(source: source, kind: kind, allowsNetwork: $allowsNetwork)
        }
        #endif
    }

    @ViewBuilder
    private func page(interactive: Bool) -> some View {
        #if canImport(UIKit)
        HTMLPreviewPage(
            html: HTMLSandbox.document(source: shown ?? source, kind: kind), allowsNetwork: $allowsNetwork,
            interactive: interactive
        )
        .accessibilityLabel(kind == .svg ? "SVG preview" : "HTML preview")
        #else
        Text("Preview is available on iOS.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { expanded.toggle() }
            } label: {
                Label(
                    expanded ? "Collapse" : "Expand",
                    systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                )
            }
            Button { fullScreen = true } label: {
                Label("Full Screen", systemImage: "rectangle.expand.vertical")
            }
            Spacer(minLength: 0)
            NetworkMenu(allowsNetwork: $allowsNetwork) {
                Label(allowsNetwork ? "Network On" : "Network Off", systemImage: allowsNetwork ? "network" : "network.slash")
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(height: 34)
    }
}

/// The per-block network switch: a menu with one toggle and what it means.
private struct NetworkMenu<Content: View>: View {
    @Binding var allowsNetwork: Bool
    @ViewBuilder let label: Content

    var body: some View {
        Menu {
            Section("Lets this page load images, scripts, fonts, videos and frames from the internet, and send requests.") {
                Toggle(isOn: $allowsNetwork) {
                    Label("Allow Network Access", systemImage: "network")
                }
            }
        } label: {
            label.frame(minHeight: 28)
        }
        .accessibilityLabel("Preview network access")
        .accessibilityValue(allowsNetwork ? "On" : "Off")
    }
}

#if canImport(UIKit)

/// The page with its "External content blocked · Allow" notice, an overlay: showing or hiding it moves nothing.
private struct HTMLPreviewPage: View {
    let html: String
    @Binding var allowsNetwork: Bool
    let interactive: Bool
    var extendsUnderHomeIndicator = false

    @Environment(\.openURL) private var openURL
    @State private var blocked = 0

    var body: some View {
        HTMLPreviewWebView(
            html: html, allowsNetwork: allowsNetwork, interactive: interactive,
            openLink: { openURL($0) },
            onBlocked: { count in withAnimation(.easeOut(duration: 0.2)) { blocked = count } }
        )
        .ignoresSafeArea(edges: extendsUnderHomeIndicator ? .bottom : [])
        .overlay(alignment: .bottom) {
            if blocked > 0, !allowsNetwork {
                Button { allowsNetwork = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "network.slash")
                        Text("External content blocked")
                        Text("·").foregroundStyle(.secondary)
                        Text("Allow").fontWeight(.semibold).foregroundStyle(.tint)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .transition(.opacity)
                .accessibilityLabel("External content blocked")
                .accessibilityHint("Allows this preview to use the network")
            }
        }
        .onChange(of: allowsNetwork) { blocked = 0 }
    }
}

/// The preview in a full-screen cover: the page scrolls and interacts freely.
private struct HTMLFullScreenView: View {
    let source: String
    let kind: HTMLSandbox.Kind
    @Binding var allowsNetwork: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HTMLPreviewPage(
                html: HTMLSandbox.document(source: source, kind: kind), allowsNetwork: $allowsNetwork, interactive: true,
                extendsUnderHomeIndicator: true
            )
            .navigationTitle(kind == .svg ? "SVG" : "HTML")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    NetworkMenu(allowsNetwork: $allowsNetwork) {
                        Image(systemName: allowsNetwork ? "network" : "network.slash")
                    }
                }
            }
        }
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

/// Hands script messages to the coordinator without the user content controller keeping the coordinator alive.
@MainActor
private final class BlockedMessageHandler: NSObject, WKScriptMessageHandler {
    var onBlocked: (String) -> Void = { _ in }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let uri = message.body as? String { onBlocked(uri) }
    }
}

/// A web view with no persistent data, JavaScript on, window opening off, and top-level navigation limited to its own page.
///
/// - No network: the page comes from `PreviewSchemeHandler` with the policy as a header.
/// - Network: the page is loaded with an `https` base URL (`HTMLSandbox.networkBaseURL`), so embedded players see a
///   valid origin and `Referer`; its policy travels as a leading `<meta>` (`HTMLSandbox.guarded`).
///
/// Inline media playback is on (a video plays in the page, not in a full-screen player) and element full screen works.
/// Playback still starts only from a tap, so a reply never makes a sound by itself.
private struct HTMLPreviewWebView: UIViewRepresentable {
    let html: String
    let allowsNetwork: Bool
    let interactive: Bool
    let openLink: (URL) -> Void
    /// The number of distinct external requests the page's policy refused so far (0 when the page (re)loads).
    let onBlocked: (Int) -> Void

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let handler = PreviewSchemeHandler()
        let messages = BlockedMessageHandler()
        var loaded: String?
        var loads = 0
        var allowsNetwork = false
        var openLink: (URL) -> Void = { _ in }
        var onBlocked: (Int) -> Void = { _ in }
        /// The URL of the page load we asked for and no navigation has claimed yet.
        private var expected: URL?
        private var blockedURIs: Set<String> = []

        override init() {
            super.init()
            messages.onBlocked = { [weak self] uri in self?.receive(blocked: uri) }
        }

        func expectLoad(of url: URL) { expected = url }

        func receive(blocked uri: String) {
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
                isLinkClick: navigationAction.navigationType == .linkActivated, allowNetwork: allowsNetwork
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
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.allowsInlineMediaPlayback = true
        configuration.setURLSchemeHandler(context.coordinator.handler, forURLScheme: PreviewSchemeHandler.scheme)
        // Reports what the page's policy refused. A world of its own, so the page cannot see or fake the messages.
        let world = WKContentWorld.world(name: "HermesPreviewPolicy")
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.violationScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
        )
        configuration.userContentController.add(context.coordinator.messages, contentWorld: world, name: "blocked")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        // A page is a page: white, in light appearance, whatever the app looks like.
        web.overrideUserInterfaceStyle = .light
        web.isOpaque = true
        web.backgroundColor = .white
        web.scrollView.backgroundColor = .white
        return web
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeAllUserScripts()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.stopLoading()
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        web.scrollView.isScrollEnabled = interactive
        let coordinator = context.coordinator
        coordinator.openLink = openLink
        coordinator.onBlocked = onBlocked
        coordinator.allowsNetwork = allowsNetwork
        let key = "\(allowsNetwork)|\(html)"
        guard coordinator.loaded != key else { return }
        coordinator.loaded = key
        coordinator.loads += 1
        if allowsNetwork {
            let policy = HTMLSandbox.contentSecurityPolicy(allowNetwork: true)
            coordinator.expectLoad(of: HTMLSandbox.networkBaseURL)
            web.loadHTMLString(HTMLSandbox.guarded(html, policy: policy), baseURL: HTMLSandbox.networkBaseURL)
        } else if let url = URL(string: "\(PreviewSchemeHandler.scheme)://page/index.html?n=\(coordinator.loads)") {
            coordinator.handler.html = html
            coordinator.handler.policy = HTMLSandbox.contentSecurityPolicy(allowNetwork: false)
            coordinator.expectLoad(of: url)
            web.load(URLRequest(url: url))
        }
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
}

#endif
