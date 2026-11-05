import Foundation
import HermesCore
import Security
import Synchronization

/// Keychain failure with the raw `OSStatus` (`SecCopyErrorMessageString` gives the text).
public struct KeychainError: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: OSStatus

    public var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "Keychain error \(status): \(message)"
    }
}

/// Persists the signed-in `Account` (JSON) as one generic-password item, readable after the first unlock and never
/// synced or backed up off the device.
public struct KeychainAccountStore: AccountStoring {
    private let service: String
    private let accountName = "current"

    public init(service: String = "xyz.kuvshynov.hermes.account") {
        self.service = service
    }

    private var identity: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName,
        ]
    }

    public func load() throws -> Account? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { throw KeychainError(status: errSecDecode) }
        return try JSONDecoder().decode(Account.self, from: data)
    }

    /// Update-or-add; the item is never deleted first, so a crash mid-save cannot lose the previous account.
    public func save(_ account: Account) throws {
        let data = try JSONEncoder().encode(account)
        let attributes = [
            kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as CFDictionary
        let update = SecItemUpdate(identity as CFDictionary, attributes)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }

        var add = identity
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // A concurrent first save added the item between our update and add: update it instead.
            let retry = SecItemUpdate(identity as CFDictionary, attributes)
            guard retry == errSecSuccess else { throw KeychainError(status: retry) }
            return
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func clear() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Thread-safe in-memory store for tests and previews.
public final class InMemoryAccountStore: AccountStoring {
    private let storage: Mutex<Account?>

    public init(account: Account? = nil) {
        storage = Mutex(account)
    }

    public func load() throws -> Account? { storage.withLock { $0 } }
    public func save(_ account: Account) throws { storage.withLock { $0 = account } }
    public func clear() throws { storage.withLock { $0 = nil } }
}
