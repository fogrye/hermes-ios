import Foundation
import HermesCore

/// Token refresh: single flight, a backoff when it fails for a reason other than the grant, and the renewal a holder that must
/// not rotate the grant (the Watch) goes through instead (see `DashboardClient`).
extension DashboardClient {
    /// Single-flight refresh. `staleAccessToken` is the token that just failed (or is about to expire): when the
    /// account already holds a different one, another caller refreshed in the meantime.
    func refresh(replacing staleAccessToken: String) async throws {
        guard case let .bearer(current) = account.credential else { throw expire() }
        guard current.accessToken == staleAccessToken else { return }
        if let inFlight = refreshTask {
            try await inFlight.value
            return
        }
        if let block = refreshBlock, now() < block.until { throw block.error }
        if renewal == nil, current.refreshToken == nil { throw expire() }
        let task = Task { try await self.performRefresh(current: current) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            try await task.value
            refreshFailures = 0
            refreshBlock = nil
        } catch let ended as AuthError {
            throw ended
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            noteRefreshFailure(error)
            throw error
        }
    }

    /// The next refresh waits: 2 s, doubling, at most 5 min, or as long as `Retry-After` asked.
    private func noteRefreshFailure(_ error: any Error) {
        refreshFailures += 1
        let doubling = Self.refreshBackoffBase * pow(2, Double(min(refreshFailures - 1, 16)))
        let wait = min(max(doubling, retryAfterHint ?? 0), Self.refreshBackoffCap)
        retryAfterHint = nil
        refreshBlock = (now().addingTimeInterval(wait), error)
        Self.log.notice("a token refresh failed (\(self.refreshFailures) in a row); the next one waits \(Int(wait)) s")
    }

    /// Whether the access token should be replaced before the next request: expiring and refreshable, or (a holder that asks
    /// its owner) expiring.
    func dueForRefresh(_ tokens: TokenSet) -> Bool {
        if tokens.needsRefresh(now: now()) { return true }
        guard renewal != nil, tokens.refreshToken == nil, let expiresAt = tokens.expiresAt else { return false }
        return expiresAt.timeIntervalSince(now()) <= 60
    }

    /// A new access token from the owner of the grant, kept without whatever refresh token came with it.
    func renew(_ current: TokenSet, through renewal: TokenRenewal) async throws {
        var tokens = try await renewal(current)
        tokens.refreshToken = nil
        account.credential = .bearer(tokens)
        persistIfStillSignedIn(replacing: current)
    }

    /// The access token a holder that never refreshes (the Watch) may use: the account's own, replaced first when `stale` is
    /// the one that was refused or this one is about to expire. Only the owner of the grant answers this.
    public func tokens(replacing stale: String?) async throws -> TokenSet {
        guard case let .bearer(current) = account.credential else { throw AuthError.sessionExpired }
        if current.accessToken == stale || current.needsRefresh(now: now()) { try await refresh(replacing: current.accessToken) }
        guard case let .bearer(fresh) = account.credential else { throw AuthError.sessionExpired }
        return fresh
    }

    /// A holder that asks its owner takes a newer access token the owner pushed, so that it need not ask.
    public func adopt(newer tokens: TokenSet) {
        guard renewal != nil, case let .bearer(current) = account.credential,
              let incoming = tokens.expiresAt, incoming > (current.expiresAt ?? .distantPast) else { return }
        var accepted = tokens
        accepted.refreshToken = nil
        account.credential = .bearer(accepted)
        refreshBlock = nil
        refreshFailures = 0
    }
}
