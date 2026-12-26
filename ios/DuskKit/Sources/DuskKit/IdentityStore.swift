import Foundation
import Security

/// Where this device's identity is kept between launches.
///
/// A protocol because the Keychain is awkward to test — a test bundle is not
/// a signed app and may have no keychain to reach — and because the store is
/// the one piece a host app might reasonably want to supply itself.
public protocol IdentityStoring: Sendable {
    func load() throws -> Identity?
    func save(_ identity: Identity) throws
    func clear() throws
}

/// Load the stored identity, or mint and store one.
///
/// The only function most callers need. Minting is the expensive, *once*
/// path: a second identity is a second client to every host and has to pair
/// again, so this reads first and mints only when there is nothing to read.
extension IdentityStoring {
    public func loadOrCreate(using dusk: Dusk, commonName: String) async throws -> Identity {
        if let existing = try load() {
            return existing
        }
        let minted = try await dusk.generateIdentity(commonName: commonName)
        try save(minted)
        return minted
    }
}

public enum IdentityStoreError: Error, Equatable {
    /// The Keychain refused, with its own status code. Worth surfacing: the
    /// difference between "nothing stored" and "could not be read" decides
    /// whether minting again is safe.
    case keychain(OSStatus)
    case malformed
}

// ---------------------------------------------------------------- Keychain

/// The Keychain, which is where a private key belongs on Apple platforms.
///
/// Stored as one generic-password item holding both PEMs as JSON, so reading
/// the identity is one call and one authorisation rather than two that can
/// half-succeed — the same reason `account::Stored` is one keystore entry on
/// the desktop.
///
/// `kSecAttrAccessibleAfterFirstUnlock` rather than the stricter
/// `WhenUnlocked`: Dusk should be able to re-probe hosts from the background
/// after a reboot without the person having unlocked the device first, and
/// this item is useless to anyone who cannot also reach the network.
public struct KeychainIdentityStore: IdentityStoring {
    private let service: String
    private let account: String

    public init(service: String = "dev.dusk.app", account: String = "client-identity") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func load() throws -> Identity? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { throw IdentityStoreError.malformed }
            guard let identity = try? JSONDecoder().decode(Identity.self, from: data) else {
                throw IdentityStoreError.malformed
            }
            return identity
        case errSecItemNotFound:
            // Nothing stored yet. An ordinary first run, not a fault.
            return nil
        default:
            throw IdentityStoreError.keychain(status)
        }
    }

    public func save(_ identity: Identity) throws {
        let data = try JSONEncoder().encode(identity)

        // Update first: a plain add fails with errSecDuplicateItem once
        // anything is stored, and deleting-then-adding leaves a window with
        // no identity at all.
        let updated = SecItemUpdate(
            baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw IdentityStoreError.keychain(updated) }

        var query = baseQuery
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw IdentityStoreError.keychain(added) }
    }

    /// Forget this device's identity.
    ///
    /// Every host that paired with it keeps a certificate it will never see
    /// again, so this is "become a new client", not "sign out".
    public func clear() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw IdentityStoreError.keychain(status)
        }
    }
}

// --------------------------------------------------------------- in-memory

/// A store that forgets, for tests and previews.
///
/// Deliberately not a fallback the app silently drops to: a client that mints
/// a fresh identity on every launch pairs on every launch, and that failure
/// is much easier to see if it only ever happens where it was asked for.
public final class EphemeralIdentityStore: IdentityStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Identity?

    public init(_ stored: Identity? = nil) { self.stored = stored }

    public func load() throws -> Identity? {
        lock.withLock { stored }
    }
    public func save(_ identity: Identity) throws {
        lock.withLock { stored = identity }
    }
    public func clear() throws {
        lock.withLock { stored = nil }
    }
}
