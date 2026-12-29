import Foundation
import HermesCore
import os

/// What a sign-in proxy's answer means for the account (see the type's doc: a proxy answer never signs the account out).
extension DashboardClient {
    enum CoreCheck {
        case accepted, rejected, challenged, unknown
    }

    /// The answer to `request` when it came from the gateway; `ProxyAnswered` when a sign-in proxy answered instead.
    func gatewayAnswered(
        _ request: URLRequest, _ data: Data, _ response: HTTPURLResponse, htmlSuccessIsChallenge: Bool
    ) throws -> (Data, HTTPURLResponse) {
        if let url = request.url,
           ProxyChallenge.detect(response, data: data, requestURL: url, htmlSuccessIsChallenge: htmlSuccessIsChallenge) != nil {
            throw ProxyAnswered(status: response.statusCode)
        }
        clearProxyLapse()
        return (data, response)
    }

    /// The silent re-check, shared by every request that needs it at the same moment (a screen that fails ten calls at once
    /// asks the gateway once). A check that started with cookies that were replaced meanwhile is asked again with the new
    /// ones: its verdict must not lapse a freshly renewed session.
    func coreCheck() async -> CoreCheck {
        let generation = proxyCookieGeneration
        if let inFlight = coreCheckTask, inFlight.generation == generation { return await inFlight.task.value }
        let task = Task { await self.performCoreCheck() }
        coreCheckTask = (generation, task)
        let verdict = await task.value
        // Only the check that is current clears the field: a newer one may have taken its place.
        if let current = coreCheckTask, current.task == task { coreCheckTask = nil }
        guard generation == proxyCookieGeneration else { return await coreCheck() }
        return verdict
    }

    /// `GET /api/auth/me` with the current credential and cookies. Changes nothing, signs nobody out.
    private func performCoreCheck() async -> CoreCheck {
        var request = urlRequest(for: Call(method: .get, path: "/api/auth/me"))
        request.attachProxyCookies(account.proxyCookies, now: now())
        guard let (data, response) = try? await transport.perform(request) else { return .unknown }
        if let url = request.url,
           ProxyChallenge.detect(response, data: data, requestURL: url, htmlSuccessIsChallenge: true) != nil {
            return .challenged
        }
        switch response.statusCode {
        case 200..<300:
            clearProxyLapse()
            return .accepted
        case 401: return .rejected
        default: return .unknown
        }
    }

    /// A proxy answered one request. If it answers the core check as well its session is gone; otherwise only this request
    /// failed and the account is untouched.
    func settle(_ answered: ProxyAnswered) async -> any Error {
        let verdict = await coreCheck()
        if Task.isCancelled { return CancellationError() }
        switch verdict {
        case .challenged: return lapseProxy()
        case .unknown: return DashboardError.unreachable("Hermes didn't answer.")
        case .accepted, .rejected: return DashboardError.http(status: answered.status, detail: nil)
        }
    }

    /// The proxy no longer accepts the account's cookies. The account stays; the owner is told once per lapse.
    func lapseProxy() -> AuthError {
        if !proxyLapsed {
            proxyLapsed = true
            onProxySessionChange(true)
        }
        return .proxySessionExpired
    }

    private func clearProxyLapse() {
        guard proxyLapsed else { return }
        proxyLapsed = false
        onProxySessionChange(false)
    }

    /// Replaces the proxy cookies after the user signed in to the proxy again.
    public func renewProxyCookies(_ cookies: [ProxyCookie]) {
        account.proxyCookies = cookies
        // A verdict reached with the old cookies says nothing about the new ones: checks that are running keep their
        // generation and are discarded when they land (`coreCheck`).
        proxyCookieGeneration += 1
        coreCheckTask = nil
        persistProxyCookies()
        clearProxyLapse()
    }

    /// Writes the new cookies into the stored account, which keeps whatever tokens it holds (a rotated refresh is not undone).
    private func persistProxyCookies() {
        guard let store else { return }
        do {
            guard var stored = try store.load(), stored.server == account.server else { return }
            stored.proxyCookies = account.proxyCookies
            try store.save(stored)
        } catch {
            Self.log.error("could not persist the renewed proxy cookies: \(String(describing: error), privacy: .private)")
        }
    }

    /// `request` delivered with the current credential: refresh first when the access token is about to expire, and once
    /// more after a 401. `deliver` performs one attempt (a data exchange, a download, an upload) and throws `ProxyAnswered`
    /// when a sign-in proxy answered.
    func authenticated<Body: Sendable>(
        _ request: () -> URLRequest, scope: Scope, deliver: (URLRequest) async throws -> (Body, HTTPURLResponse)
    ) async throws -> (Body, HTTPURLResponse) {
        try gate.checkOpen()
        if didExpire { throw AuthError.sessionExpired }

        if case let .bearer(tokens) = account.credential, dueForRefresh(tokens) {
            do {
                try await refresh(replacing: tokens.accessToken)
            } catch AuthError.sessionExpired {
                throw AuthError.sessionExpired
            } catch AuthError.proxySessionExpired {
                throw AuthError.proxySessionExpired
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Could not reach the refresh endpoint: the access token may still be good for this request.
            }
        }

        let credentialUsed = account.credential
        let first = try await attempt(request(), deliver: deliver)
        guard first.1.statusCode == 401 else { return first }

        if scope == .side {
            switch await coreCheck() {
            case .challenged: throw lapseProxy()
            case .accepted, .unknown: return first  // this request's own refusal; the account is fine
            case .rejected: break  // the core API refuses the credential too: the refresh below decides
            }
        }

        guard case let .bearer(tokens) = credentialUsed, tokens.refreshToken != nil || renewal != nil else { throw expire() }
        try await refresh(replacing: tokens.accessToken)
        let second = try await attempt(request(), deliver: deliver)
        guard second.1.statusCode == 401 else { return second }
        if scope == .side {
            switch await coreCheck() {
            case .challenged: throw lapseProxy()
            case .accepted, .unknown: return second
            case .rejected: break
            }
        }
        throw expire()
    }

    /// One delivery; a proxy answer is settled (never signs the account out by itself).
    private func attempt<Body: Sendable>(
        _ request: URLRequest, deliver: (URLRequest) async throws -> (Body, HTTPURLResponse)
    ) async throws -> (Body, HTTPURLResponse) {
        do {
            return try await deliver(request)
        } catch let answered as ProxyAnswered {
            throw await settle(answered)
        }
    }
}
