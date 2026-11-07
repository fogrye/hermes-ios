import HermesMarkdown
import SwiftUI
#if canImport(UIKit)
import UIKit
import WebKit
#endif

/// The "Preview" side of an html or svg block: the page in a sandboxed web view, a fixed height (so nothing around it
/// moves when the page loads) with Expand, Full Screen and a per-block switch for network access.
///
/// The page runs scripts but cannot reach the network (see `HTMLSandbox.contentSecurityPolicy`) and cannot navigate.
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
        HTMLPreviewWebView(
            html: HTMLSandbox.document(source: shown ?? source, kind: kind), allowsNetwork: allowsNetwork,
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
            Menu {
                Toggle(isOn: $allowsNetwork) {
                    Label("Allow Network Access", systemImage: "network")
                }
            } label: {
                Image(systemName: allowsNetwork ? "network" : "network.slash")
                    .frame(minWidth: 28, minHeight: 28)
            }
            .accessibilityLabel("Preview network access")
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(height: 34)
    }
}

#if canImport(UIKit)

/// The preview in a full-screen cover: the page scrolls and interacts freely.
private struct HTMLFullScreenView: View {
    let source: String
    let kind: HTMLSandbox.Kind
    @Binding var allowsNetwork: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HTMLPreviewWebView(
                html: HTMLSandbox.document(source: source, kind: kind), allowsNetwork: allowsNetwork, interactive: true
            )
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(kind == .svg ? "SVG" : "HTML")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Toggle(isOn: $allowsNetwork) { Label("Allow Network Access", systemImage: "network") }
                    } label: {
                        Image(systemName: allowsNetwork ? "network" : "network.slash")
                    }
                }
            }
        }
    }
}

/// Serves the page under `hermes-preview://` with its Content-Security-Policy as a response header: the policy is
/// the loader's, so the markup cannot lift it.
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

/// A web view with no persistent data, JavaScript on, window opening off, and navigation limited to its own page.
private struct HTMLPreviewWebView: UIViewRepresentable {
    let html: String
    let allowsNetwork: Bool
    let interactive: Bool

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let handler = PreviewSchemeHandler()
        var loaded: String?
        var loads = 0

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            // The page itself, loaded by us; a link, a form or a redirect goes nowhere.
            let isOurs = navigationAction.request.url?.scheme == PreviewSchemeHandler.scheme
                && navigationAction.navigationType == .other
            decisionHandler(isOurs ? .allow : .cancel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.setURLSchemeHandler(context.coordinator.handler, forURLScheme: PreviewSchemeHandler.scheme)
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        // A page is a page: white, in light appearance, whatever the app looks like.
        web.overrideUserInterfaceStyle = .light
        web.isOpaque = true
        web.backgroundColor = .white
        web.scrollView.backgroundColor = .white
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        web.scrollView.isScrollEnabled = interactive
        let coordinator = context.coordinator
        let key = "\(allowsNetwork)|\(html)"
        guard coordinator.loaded != key else { return }
        coordinator.loaded = key
        coordinator.loads += 1
        coordinator.handler.html = html
        coordinator.handler.policy = HTMLSandbox.contentSecurityPolicy(allowNetwork: allowsNetwork)
        if let url = URL(string: "\(PreviewSchemeHandler.scheme)://page/index.html?n=\(coordinator.loads)") {
            web.load(URLRequest(url: url))
        }
    }
}

#endif
