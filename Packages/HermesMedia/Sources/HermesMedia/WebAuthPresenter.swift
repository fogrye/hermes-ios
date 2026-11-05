#if os(iOS)
import AuthenticationServices
import HermesCore
import UIKit

/// Shows the sign-in page in an `ASWebAuthenticationSession` sheet while `until` runs. The real OAuth redirect lands on
/// the app's loopback listener, so the session's own callback scheme is a placeholder that is never expected to fire.
@MainActor
public final class WebAuthPresenter: BrowserAuthPresenting {
    public static let placeholderCallbackScheme = "hermes-auth"

    private let anchorProvider: (@MainActor () -> ASPresentationAnchor?)?

    /// - Parameter anchorProvider: window to present from; defaults to the key window of the foreground active scene.
    public init(anchorProvider: (@MainActor () -> ASPresentationAnchor?)? = nil) {
        self.anchorProvider = anchorProvider
    }

    public nonisolated func authenticate<T: Sendable>(
        at url: URL, until: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        typealias Outcome = AuthRaceOutcome<T>
        let sheet = await makeSheet()
        return try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask {
                try await sheet.run(url: url)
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

    private func makeSheet() -> Sheet {
        Sheet(anchorProvider: anchorProvider)
    }
}

private enum AuthRaceOutcome<T: Sendable>: Sendable {
    case sheetClosed
    case value(T)
}

/// One presentation of the sheet. Main-actor isolated, hence `Sendable`.
@MainActor
private final class Sheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchorProvider: (@MainActor () -> ASPresentationAnchor?)?
    /// Retained from `start()` until the run is resumed.
    private var session: ASWebAuthenticationSession?
    private var anchor: ASPresentationAnchor?
    /// Resumed exactly once: by the system completion handler, by `cancel()`, or on a failed start. Whichever comes
    /// first takes it; later callers find `nil`. Main-actor isolation makes that check-and-clear atomic.
    private var pending: CheckedContinuation<Void, any Error>?
    private var cancelRequested = false

    init(anchorProvider: (@MainActor () -> ASPresentationAnchor?)?) {
        self.anchorProvider = anchorProvider
    }

    /// Returns when the session ends with a callback URL; throws `AuthError.cancelled` when the user (or `cancel()`) closes it.
    func run(url: URL) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !cancelRequested else {
                    continuation.resume(throwing: AuthError.cancelled)
                    return
                }
                guard let anchor = resolveAnchor() else {
                    continuation.resume(throwing: AuthError.unexpected("No window is available to show the sign-in page."))
                    return
                }
                self.anchor = anchor
                pending = continuation
                let session = ASWebAuthenticationSession(
                    url: url, callback: .customScheme(WebAuthPresenter.placeholderCallbackScheme)
                ) { [weak self] _, error in
                    let outcome: Result<Void, any Error>
                    if let error {
                        let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                        outcome = .failure(cancelled ? AuthError.cancelled : AuthError.unexpected(error.localizedDescription))
                    } else {
                        outcome = .success(())
                    }
                    Task { @MainActor in self?.finish(outcome) }
                }
                session.prefersEphemeralWebBrowserSession = true
                session.presentationContextProvider = self
                self.session = session
                if !session.start() {
                    finish(.failure(AuthError.unexpected("Couldn't open the sign-in window.")))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    /// Dismisses the sheet and ends `run` right away; the system isn't relied on to call the completion handler.
    func cancel() {
        cancelRequested = true
        session?.cancel()
        finish(.failure(AuthError.cancelled))
    }

    private func finish(_ outcome: Result<Void, any Error>) {
        guard let continuation = pending else { return }
        pending = nil
        session = nil
        continuation.resume(with: outcome)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // `run` only starts the session once an anchor was resolved, so this is always set.
        guard let anchor else { preconditionFailure("ASWebAuthenticationSession started without a presentation anchor") }
        return anchor
    }

    /// `anchorProvider`'s window, else the key window of the foreground active scene, else any scene's window.
    private func resolveAnchor() -> ASPresentationAnchor? {
        if let window = anchorProvider?() { return window }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive }
        for scene in active + scenes {
            if let window = scene.keyWindow ?? scene.windows.first { return window }
        }
        return nil
    }
}
#endif
