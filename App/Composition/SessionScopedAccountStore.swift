import HermesCore
import Synchronization

/// The account store handed to one session's `DashboardClient`. Once revoked, saves are dropped, so a token refresh
/// that completes after sign-out can never write the signed-out account back to the Keychain.
/// The check and the write happen under one lock, so a save is either fully before `revoke()` or never happens.
final class SessionScopedAccountStore: AccountStoring, Sendable {
    private let base: any AccountStoring
    private let revoked = Mutex(false)
    /// Told after each successful save (a token refresh), still under the lock, so never after `revoke()`.
    private let didSave: @Sendable (Account) -> Void

    init(base: any AccountStoring, didSave: @escaping @Sendable (Account) -> Void = { _ in }) {
        self.base = base
        self.didSave = didSave
    }

    func load() throws -> Account? { try base.load() }

    func save(_ account: Account) throws {
        try revoked.withLock { isRevoked in
            if !isRevoked {
                try base.save(account)
                didSave(account)
            }
        }
    }

    /// Clearing is the owner's job (`AppModel`); a session never clears on its own.
    func clear() throws {}

    func revoke() {
        revoked.withLock { $0 = true }
    }
}
