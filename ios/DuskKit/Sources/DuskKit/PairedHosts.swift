import Foundation

/// A machine this device has paired with.
public struct KnownHost: Codable, Sendable, Equatable {
    /// Sunshine's own id for the machine. The key, because a host reachable
    /// at two addresses is one machine and a host that moved address is
    /// still the same one.
    public let uniqueID: String
    /// The certificate it presented when pairing, so a later probe can
    /// notice a host that has minted a new one.
    public let certPem: String
    /// What it called itself, for showing before anything has answered.
    public let name: String
}

/// Where the paired-host list is kept.
///
/// A protocol for the same reason `IdentityStoring` is one: the real backing
/// store is awkward to test, and a host app might reasonably supply its own.
public protocol PairedHostStoring: Sendable {
    func read() throws -> [KnownHost]
    func write(_ hosts: [KnownHost]) throws
}

/// The machines this device has paired with.
///
/// Worth keeping at all because a TLS probe costs a round trip, and a grid
/// that shows every machine as unpaired for the first second of every launch
/// reads as broken. This is what a card says before the first probe answers.
///
/// Deliberately **not** in the Keychain. A host's certificate is not a
/// secret — it is what the host hands to anyone who asks — and the one
/// secret involved is the client's own private key, which is in the Keychain
/// already. Putting public certificates there too would mean a keychain
/// prompt to draw a grid.
public struct PairedHosts: Sendable {
    private let store: any PairedHostStoring

    public init(store: any PairedHostStoring) {
        self.store = store
    }

    public func all() throws -> [KnownHost] {
        try store.read()
    }

    public func isPaired(_ uniqueID: String) throws -> Bool {
        try store.read().contains { $0.uniqueID == uniqueID }
    }

    public func certificate(for uniqueID: String) throws -> String? {
        try store.read().first { $0.uniqueID == uniqueID }?.certPem
    }

    /// Record a pairing, replacing anything already known for that machine.
    ///
    /// Replacing rather than appending: a host that minted a new certificate
    /// is the same machine, and two entries for it would mean a card whose
    /// pairing state depends on which one was read first.
    public func remember(uniqueID: String, certPem: String, name: String) throws {
        var hosts = try store.read().filter { $0.uniqueID != uniqueID }
        hosts.append(KnownHost(uniqueID: uniqueID, certPem: certPem, name: name))
        try store.write(hosts)
    }

    public func forget(_ uniqueID: String) throws {
        try store.write(try store.read().filter { $0.uniqueID != uniqueID })
    }
}

// ----------------------------------------------------------------- on disk

/// The list as a JSON file in Application Support.
public struct FilePairedHostStore: PairedHostStoring {
    private let url: URL

    /// `nil` uses Application Support, which is where a list that should
    /// survive a relaunch but is not a secret belongs.
    public init(url: URL? = nil) {
        if let url {
            self.url = url
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? FileManager.default.temporaryDirectory
            self.url = base.appendingPathComponent("dev.dusk.app/paired-hosts.json")
        }
    }

    public func read() throws -> [KnownHost] {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            // Nothing stored yet. An ordinary first run, not a fault.
            return []
        }
        return try JSONDecoder().decode([KnownHost].self, from: data)
    }

    public func write(_ hosts: [KnownHost]) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Atomic, so a crash mid-write leaves the old list rather than half
        // of a new one — the same reason `Store::write_atomically` exists.
        try JSONEncoder().encode(hosts).write(to: url, options: .atomic)
    }
}

// --------------------------------------------------------------- in memory

/// A list that forgets, for tests and previews.
public final class EphemeralPairedHostStore: PairedHostStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: [KnownHost] = []

    public init() {}

    public func read() throws -> [KnownHost] {
        lock.withLock { hosts }
    }
    public func write(_ hosts: [KnownHost]) throws {
        lock.withLock { self.hosts = hosts }
    }
}
