#if os(iOS)
import HermesCore
import os
import UIKit
import WebKit

/// Signs the user in to a sign-in proxy (Authelia, Cloudflare Access, oauth2-proxy, …) in a sheet with a `WKWebView`,
/// and runs Hermes' own browser sign-in (`/auth/native/authorize`) in the same kind of sheet afterwards.
///
/// Both sheets use the same persistent cookie store for the gateway (`WKWebsiteDataStore(forIdentifier:)`, one per
/// origin): the proxy remembers the device between sign-ins, the second sheet reaches Hermes through the session the
/// first one established, and nothing is shared with Safari or with other gateways. Passkeys are handled by WebKit
/// itself and need the app's `webcredentials` associated domain for the proxy's relying-party ID.
@MainActor
public final class ProxyAuthPresenter: ProxyAuthPresenting {
    private let hostProvider: (@MainActor () -> UIViewController?)?

    /// - Parameter hostProvider: view controller to present from; defaults to the top-most one of the foreground scene.
    public init(hostProvider: (@MainActor () -> UIViewController?)? = nil) {
        self.hostProvider = hostProvider
    }

    nonisolated public func signIn(at url: URL, accepts: @escaping @Sendable ([ProxyCookie]) async -> Bool) async throws -> [ProxyCookie] {
        let sheet = await ProxySignInSheet(origin: url, hostProvider: hostProvider)
        return try await sheet.run(url: url, mode: .signIn(gateway: url, accepts: accepts))
    }

    /// Hermes' native browser sign-in: shows `url` (the authorize URL) while `until` (the loopback listener) waits for the
    /// redirect. The loopback page loads inside the sheet like in any browser; the sheet closes when `until` finishes.
    nonisolated public func authenticate<T: Sendable>(
        at url: URL, until: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let sheet = await ProxySignInSheet(origin: url, hostProvider: hostProvider)
        return try await withThrowingTaskGroup(of: SheetOutcome<T>.self) { group in
            group.addTask {
                _ = try await sheet.run(url: url, mode: .hold)
                return .sheetClosed
            }
            group.addTask { .value(try await until()) }

            do {
                while let outcome = try await group.next() {
                    if case .value(let value) = outcome {
                        await sheet.cancel()
                        group.cancelAll()
                        return value
                    }
                }
            } catch {
                // Sheet closed by the user (`AuthError.cancelled`) or `until` failed: tear down the other side.
                await sheet.cancel()
                group.cancelAll()
                throw error
            }
            throw AuthError.cancelled
        }
    }
}

/// What ended first in the browser sign-in race.
private enum SheetOutcome<T: Sendable>: Sendable {
    case sheetClosed
    case value(T)
}

/// One presentation of the sign-in sheet. Main-actor isolated, hence `Sendable`.
@MainActor
private final class ProxySignInSheet: NSObject, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
    enum Mode {
        /// Proxy sign-in: finishes by itself (see `ProxyAuthPresenting.signIn`).
        case signIn(gateway: URL, accepts: @Sendable ([ProxyCookie]) async -> Bool)
        /// Browser sign-in: stays until `cancel()` (the caller's loopback listener decides when it is over).
        case hold
    }

    private static let log = Logger(subsystem: "xyz.kuvshynov.hermes", category: "auth")

    private let hostProvider: (@MainActor () -> UIViewController?)?
    private let webView: WKWebView
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var navigationController: UINavigationController?
    private var mode: Mode = .hold
    /// Resumed exactly once by whichever of cancel / failure / success comes first.
    private var pending: CheckedContinuation<[ProxyCookie], any Error>?
    private var cancelRequested = false
    /// Probe bookkeeping: one `accepts` call at a time, only for cookie sets it has not judged yet.
    private var probing = false
    private var recheck = false
    private var judged: Set<String> = []

    init(origin: URL, hostProvider: (@MainActor () -> UIViewController?)?) {
        self.hostProvider = hostProvider
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: ProxyDataStoreID.identifier(for: origin))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.accessibilityIdentifier = "proxy.webview"
    }

    func run(url: URL, mode: Mode) async throws -> [ProxyCookie] {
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
                self.mode = mode
                pending = continuation
                Self.log.info("sheet opening for \(url.host ?? "?", privacy: .private(mask: .hash))\(url.path, privacy: .private) (\(mode.label, privacy: .public))")
                host.present(makeController(title: url.host), animated: true)
                webView.load(URLRequest(url: url))
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    // MARK: Sheet

    private func makeController(title: String?) -> UINavigationController {
        let content = UIViewController()
        content.view = webView
        content.title = title
        content.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() }
        )
        content.navigationItem.leftBarButtonItem?.accessibilityIdentifier = "proxy.cancel"
        let spinnerItem = UIBarButtonItem(customView: spinner)
        // The system draws a glass capsule behind a bar item; with the spinner stopped (hidden) that was an empty bubble.
        spinnerItem.hidesSharedBackground = true
        content.navigationItem.rightBarButtonItem = spinnerItem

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

    func cancel() {
        cancelRequested = true
        finish(.failure(AuthError.cancelled))
    }

    private func finish(_ outcome: Result<[ProxyCookie], any Error>) {
        guard let continuation = pending else { return }
        pending = nil
        switch outcome {
        case let .success(cookies):
            Self.log.info("sheet finished with \(cookies.count) cookies: \(cookies.map(\.name).joined(separator: ","), privacy: .private)")
        case let .failure(error):
            Self.log.info("sheet closed: \(String(describing: error), privacy: .private)")
        }
        webView.stopLoading()
        webView.navigationDelegate = nil
        navigationController?.dismiss(animated: true)
        navigationController = nil
        continuation.resume(with: outcome)
    }

    // MARK: Proxy sign-in progress

    /// Proxy sign-in only. Done when the gateway accepts the web view's cookies (`accepts`) or the web view is back on a
    /// gateway page outside `/auth`. Runs after pages commit and finish, one probe at a time.
    private func evaluate() {
        guard pending != nil, case let .signIn(gateway, accepts) = mode, let host = gateway.host else { return }
        guard !probing else {
            recheck = true
            return
        }
        probing = true
        let returned = ProxySignInProgress.hasReturned(to: gateway, current: webView.url)
        let store = webView.configuration.websiteDataStore.httpCookieStore
        Task { [weak self] in
            let cookies = await store.allCookies().map(ProxyCookie.init).proxyCookies(forGatewayHost: host)
            guard let self else { return }
            let key = cookies.map { "\($0.name)=\($0.value)" }.sorted().joined(separator: "&")
            var done = returned
            if !done, !cookies.isEmpty, judged.insert(key).inserted {
                done = await accepts(cookies)
                let names = cookies.map(\.name).joined(separator: ",")
                Self.log.info("gateway \(done ? "accepts" : "does not accept", privacy: .public) cookies \(names, privacy: .private)")
            }
            probing = false
            if done {
                finish(.success(cookies))
            } else if recheck {
                recheck = false
                evaluate()
            }
        }
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        spinner.startAnimating()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationController?.topViewController?.title = webView.url?.host
        Self.log.debug("web view at \(webView.url?.host ?? "?", privacy: .private(mask: .hash))\(webView.url?.path ?? "", privacy: .private)")
        evaluate()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        spinner.stopAnimating()
        evaluate()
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
        Self.log.error("web view load failed: \(nsError.domain, privacy: .public) \(nsError.code) \(nsError.localizedDescription, privacy: .private)")
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        finish(.failure(DashboardError.unreachable(error.localizedDescription)))
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        cancel()
    }
}

private extension ProxySignInSheet.Mode {
    var label: String {
        switch self {
        case .signIn: "proxy sign-in"
        case .hold: "browser sign-in"
        }
    }
}
#endif
