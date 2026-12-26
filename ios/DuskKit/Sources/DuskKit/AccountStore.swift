import Foundation
import Security

/// Where this device's sign-in is kept between launches.
///
/// One opaque blob: the GitHub token, this device's signing key and the key
/// sealed messages are addressed to. Nothing here reads inside it, which is
/// deliberate — a store that cannot see a token cannot print one.
///
/// A protocol for the reason `IdentityStoring` is one: the Keychain is
/// awkward to test, since a test bundle is not a signed app and may have no
/// keychain to reach at all.
public protocol AccountStoring: Sendable {
    /// `nil` is a settled "this device has no sign-in". A throw is "the
    /// Keychain would not say", which is **not** the same thing: signing in
    /// over the second mints a replacement identity, orphans this device's
    /// entry on the account and loses every sealed message addressed to it.
    func load() throws -> String?
    func save(_ stored: String) throws
    func clear() throws
}

public enum AccountStoreError: Error, Equatable {
    case keychain(OSStatus)
    case malformed
}

// ----------------------------------------------------------------- Keychain

/// The Keychain, which is the only place any of this belongs.
///
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, which is stricter than the
/// identity's `AfterFirstUnlock`, and stricter for two reasons. *This device
/// only* keeps the sign-in out of an iCloud Keychain backup and off a
/// restored device: a second device carrying this blob would be a second
/// machine answering to the same entry on the account, with the same key.
/// *When unlocked* because nothing here runs with the device locked — the
/// grid and its pairing are things a person is looking at.
public struct KeychainAccountStore: AccountStoring {
    private let service: String
    private let account: String

    public init(service: String = "dev.dusk.app", account: String = "github-account") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // The modern keychain. On iOS this is the only one there is and
            // the key changes nothing; on a Mac it is what makes
            // `kSecAttrAccessible` mean anything at all — the old file-based
            // keychain silently ignores it, so a sign-in written there would
            // have none of the protection below. Asking for it on both
            // platforms keeps one set of rules rather than two.
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func load() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
                throw AccountStoreError.malformed
            }
            return text
        case errSecItemNotFound:
            // Nothing stored. An ordinary signed-out device, not a fault.
            return nil
        default:
            throw AccountStoreError.keychain(status)
        }
    }

    public func save(_ stored: String) throws {
        guard let data = stored.data(using: .utf8) else { throw AccountStoreError.malformed }

        // Update first: a plain add fails with errSecDuplicateItem once
        // anything is stored, and deleting then adding leaves a window with
        // no sign-in at all.
        let updated = SecItemUpdate(
            baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw AccountStoreError.keychain(updated) }

        var query = baseQuery
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw AccountStoreError.keychain(added) }
    }

    public func clear() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AccountStoreError.keychain(status)
        }
    }
}

// ---------------------------------------------------------------- in memory

/// A store that forgets, for tests and previews.
///
/// Not a fallback the app drops to: a sign-in that vanishes at the next
/// launch leaves a device that is a stranger to its own account, and that
/// failure is much easier to see if it only happens where it was asked for.
public final class EphemeralAccountStore: AccountStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    /// What to throw instead of answering, for the case that matters most:
    /// a Keychain that will not say.
    private let failure: (any Error)?

    public init(_ stored: String? = nil, failing: (any Error)? = nil) {
        self.stored = stored
        self.failure = failing
    }

    public func load() throws -> String? {
        if let failure { throw failure }
        return lock.withLock { stored }
    }

    public func save(_ stored: String) throws {
        if let failure { throw failure }
        lock.withLock { self.stored = stored }
    }

    public func clear() throws {
        lock.withLock { stored = nil }
    }
}
