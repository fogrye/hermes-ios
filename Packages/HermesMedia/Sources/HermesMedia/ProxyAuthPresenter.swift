#if os(iOS)
import HermesCore
import UIKit
import WebKit

/// Signs the user in to a sign-in proxy (Authelia, Cloudflare Access, oauth2-proxy, …) in a sheet with a `WKWebView`.
///
/// Every attempt gets its own `WKWebsiteDataStore.nonPersistent()`: nothing the proxy page stores outlives the sheet, and
/// nothing from an earlier attempt (or from Safari) leaks in. The page is the gateway's own base URL, so the proxy
/// redirects to its login page, the user signs in (second factor included) and the proxy sends the web view back. The
/// moment it is back on the gateway's origin the proxy's session cookies are read from the web view's cookie store.
@MainActor
public final class ProxyAuthPresenter: ProxyAuthPresenting {
    private let hostProvider: (@MainActor () -> UIViewController?)?

    /// - Parameter hostProvider: view controller to present from; defaults to the top-most one of the foreground scene.
    public init(hostProvider: (@MainActor () -> UIViewController?)? = nil) {
        self.hostProvider = hostProvider
    }

    nonisolated public func signIn(at url: URL) async throws -> [ProxyCookie] {
        let sheet = await ProxySignInSheet(hostProvider: hostProvider)
        return try await sheet.run(gateway: url)
    }
}

/// One presentation of the sign-in sheet. Main-actor isolated, hence `Sendable`.
@MainActor
private final class ProxySignInSheet: NSObject, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
    private let hostProvider: (@MainActor () -> UIViewController?)?
    private let webView: WKWebView
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var navigationController: UINavigationController?
    private var gateway: URL?
    /// Resumed exactly once by whichever of cancel / failure / success comes first.
    private var pending: CheckedContinuation<[ProxyCookie], any Error>?
    private var cancelRequested = false

    init(hostProvider: (@MainActor () -> UIViewController?)?) {
        self.hostProvider = hostProvider
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.accessibilityIdentifier = "proxy.webview"
    }

    func run(gateway: URL) async throws -> [ProxyCookie] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[ProxyCookie], any Error>) in
                guard !cancelRequested else {
                    continuation.resume(throwing: AuthError.cancelled)
                    return
                }
                guard let host = resolveHost() else {
                    continuation.resume(throwing: AuthError.unexpected("No window is available to show the sign-in page."))
                    return
                }
                self.gateway = gateway
                pending = continuation
                host.present(makeController(for: gateway), animated: true)
                webView.load(URLRequest(url: gateway))
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    // MARK: Sheet

    private func makeController(for gateway: URL) -> UINavigationController {
        let content = UIViewController()
        content.view = webView
        content.title = gateway.host
        content.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() }
        )
        content.navigationItem.leftBarButtonItem?.accessibilityIdentifier = "proxy.cancel"
        content.navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)

        let navigation = UINavigationController(rootViewController: content)
        navigation.modalPresentationStyle = .pageSheet
        // A half-typed one-time code must not be lost to a stray swipe; Cancel is always there.
        navigation.isModalInPresentation = true
        navigation.presentationController?.delegate = self
        navigationController = navigation
        return navigation
    }

    private func resolveHost() -> UIViewController? {
        var top = hostProvider?()
        if top == nil {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let active = scenes.filter { $0.activationState == .foregroundActive }
            for scene in active + scenes {
                if let root = (scene.keyWindow ?? scene.windows.first)?.rootViewController {
                    top = root
                    break
                }
            }
        }
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    private func cancel() {
        cancelRequested = true
        finish(.failure(AuthError.cancelled))
    }

    private func finish(_ outcome: Result<[ProxyCookie], any Error>) {
        guard let continuation = pending else { return }
        pending = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        navigationController?.dismiss(animated: true)
        navigationController = nil
        continuation.resume(with: outcome)
    }

    // MARK: Navigation

    /// The proxy let the web view through: it is on the gateway's origin. The cookies are in the store by then (they
    /// arrive with the redirect responses that got it here).
    private func completeIfReturned() {
        guard let gateway, pending != nil, ProxySignInProgress.hasReturned(to: gateway, current: webView.url) else { return }
        guard let host = gateway.host else { return }
        let store = webView.configuration.websiteDataStore.httpCookieStore
        Task { [weak self] in
            let cookies = await store.allCookies()
            self?.finish(.success(cookies.map(ProxyCookie.init).scoped(toHost: host)))
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        spinner.startAnimating()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationController?.topViewController?.title = webView.url?.host
        completeIfReturned()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        spinner.stopAnimating()
        completeIfReturned()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        spinner.stopAnimating()
        report(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        spinner.stopAnimating()
        report(error)
    }

    /// A load the page itself interrupted (`NSURLErrorCancelled`, e.g. a JavaScript redirect) is not a failure.
    private func report(_ error: any Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        finish(.failure(DashboardError.unreachable(error.localizedDescription)))
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        cancel()
    }
}
#endif
