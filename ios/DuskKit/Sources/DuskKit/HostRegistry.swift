import Foundation

/// A machine as a card would show it.
///
/// One per *machine*, not per address: a host reachable over Wi-Fi and a VPN
/// advertises twice, and two cards for one tower is the bug this type exists
/// to prevent. `uniqueID` is Sunshine's own key and is what collapses them.
public struct Machine: Identifiable, Sendable, Equatable {
    /// Sunshine's `uniqueid` once the host has answered; until then the
    /// address, so a machine still has a stable identity while it is being
    /// probed for the first time.
    public var id: String { uniqueID ?? address }

    public let address: String
    public var uniqueID: String?
    /// What the machine calls itself, preferring what it said over what
    /// Bonjour advertised — Bonjour names are frequently stale.
    public var name: String
    public var reachability: Reachability
    public var pairing: Host.Pairing
    public var activity: Host.Activity
    public var details: Host.Details?
    /// Whether this device has paired with this machine before.
    ///
    /// Read from the stored list once the machine has said who it is, which
    /// is why it cannot precede the *first* probe: the key is Sunshine's
    /// `uniqueid` and that only arrives with an answer. What it saves is the
    /// TLS round trip — a plain probe reports pairing as `unknown`, and a
    /// grid that showed every machine as unpaired until the TLS probe landed
    /// would read as broken.
    ///
    /// Deliberately *not* folded into `pairing`. Only the host can say
    /// whether it still trusts this certificate, and it may have forgotten
    /// it; this is what the device remembers, which is a different claim.
    public var pairedBefore: Bool = false

    public enum Reachability: Sendable, Equatable {
        case online(rttMs: UInt32)
        case offline(why: String)
        /// Found, not yet asked.
        case unknown
    }

    public var isOnline: Bool {
        if case .online = reachability { return true }
        return false
    }
}

/// Everything the grid shows, kept current.
///
/// Browses for hosts, resolves each to an address, and probes it — over TLS
/// when there is an identity, which is the only way to know whether a host
/// is paired.
///
/// `@MainActor` because this is view state: SwiftUI observes `machines`, and
/// anything mutating it from elsewhere is a data race the compiler should
/// catch. The blocking work happens inside `Dusk`, which is its own actor.
@MainActor
@Observable
public final class HostRegistry {
    public private(set) var machines: [Machine] = []
    /// True while a browse is in flight and nothing has answered yet, so the
    /// view can say "looking" rather than "no machines".
    public private(set) var isSearching = false

    private let dusk: Dusk
    private let browser: HostBrowser
    private let identity: Identity?
    private let known: PairedHosts?
    private var pollTask: Task<Void, Never>?

    /// `identity` nil means plain probes only: hosts will report their
    /// pairing as `.unknown`, because Sunshine tells everyone the same thing
    /// over plain HTTP.
    public init(
        dusk: Dusk = Dusk(),
        browser: HostBrowser = HostBrowser(),
        identity: Identity?,
        known: PairedHosts? = nil
    ) {
        self.dusk = dusk
        self.browser = browser
        self.identity = identity
        self.known = known
    }

    /// Browse, and keep probing whatever is found until cancelled.
    public func start(every interval: Duration = .seconds(5)) {
        guard pollTask == nil else { return }
        isSearching = true

        pollTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.watchForHosts() }
                group.addTask { await self.pollForever(every: interval) }
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
        Task { await browser.stop() }
    }

    /// Add a machine by address, for a host mDNS cannot reach.
    ///
    /// Multicast rarely survives a VPN hop, so this is a peer of discovery
    /// rather than a fallback — the same conclusion the desktop reached.
    public func add(address: String, name: String? = nil) {
        guard !machines.contains(where: { $0.address == address }) else { return }
        machines.append(
            Machine(
                address: address, uniqueID: nil, name: name ?? address,
                reachability: .unknown, pairing: .unknown, activity: .unknown, details: nil))
    }

    // ------------------------------------------------------------ browsing

    private func watchForHosts() async {
        for await found in await browser.hosts() {
            for host in found {
                guard let address = await browser.resolve(host) else { continue }
                // Resolve gives an address; the probe gives the real name, so
                // Bonjour's is only a placeholder until the host answers.
                add(address: address, name: host.name)
            }
            if !found.isEmpty { isSearching = false }
        }
    }

    // ------------------------------------------------------------- probing

    private func pollForever(every interval: Duration) async {
        while !Task.isCancelled {
            await probeAll()
            isSearching = false
            try? await Task.sleep(for: interval)
        }
    }

    private func probeAll() async {
        // Snapshot the addresses: probing is slow and `machines` may gain
        // entries from the browser while this runs.
        let addresses = machines.map(\.address)
        await withTaskGroup(of: (String, Result<Host, Error>).self) { group in
            for address in addresses {
                group.addTask { [dusk, identity] in
                    do {
                        let host =
                            if let identity {
                                try await dusk.probe(address, as: identity)
                            } else {
                                try await dusk.probe(address)
                            }
                        return (address, .success(host))
                    } catch {
                        return (address, .failure(error))
                    }
                }
            }
            for await (address, result) in group {
                apply(result, to: address)
            }
        }
        collapseDuplicates()
    }

    /// Internal rather than private so the tests can drive it with a
    /// scripted reply: the alternative is a fake host over real TCP for what
    /// is a pure state transition.
    func apply(_ result: Result<Host, Error>, to address: String) {
        guard let i = machines.firstIndex(where: { $0.address == address }) else { return }
        switch result {
        case .success(let host):
            machines[i].uniqueID = host.uniqueID
            machines[i].name = host.hostname ?? machines[i].name
            machines[i].reachability = .online(rttMs: host.rttMs)
            machines[i].pairing = host.pairing
            machines[i].activity = host.activity
            machines[i].details = host.details
            // Once it has said who it is, the stored list can answer whether
            // this device has paired with it before.
            if let uniqueID = host.uniqueID, let known {
                machines[i].pairedBefore = (try? known.isPaired(uniqueID)) ?? false
            }
        case .failure(let error):
            let why =
                if case DuskError.failed(let text) = error { text } else { "\(error)" }
            machines[i].reachability = .offline(why: why)
            // Pairing and activity are now stale rather than known. Saying a
            // machine is still "paired and idle" while it is unreachable is
            // the kind of lie a grid should not tell.
            machines[i].pairing = .unknown
            machines[i].activity = .unknown
            // `pairedBefore` is left as it was: what this device remembers
            // does not stop being true because the machine went away.
        }
    }

    /// Fold two addresses for one machine into one card.
    ///
    /// Keeps the fastest, because that is the one worth streaming over: a
    /// tower on both Wi-Fi and a VPN should not be reached over the VPN.
    func collapseDuplicates() {
        var best: [String: Machine] = [:]
        var order: [String] = []
        for machine in machines {
            guard let key = machine.uniqueID else { continue }
            if let existing = best[key] {
                best[key] = Self.faster(existing, machine)
            } else {
                best[key] = machine
                order.append(key)
            }
        }
        // Anything without a uniqueID yet has not answered and cannot be
        // folded, so it stays as it is.
        let unidentified = machines.filter { $0.uniqueID == nil }
        machines = order.compactMap { best[$0] } + unidentified
    }

    private static func faster(_ a: Machine, _ b: Machine) -> Machine {
        switch (a.reachability, b.reachability) {
        case (.online(let ra), .online(let rb)):
            return ra <= rb ? a : b
        case (.online, _):
            return a
        case (_, .online):
            return b
        default:
            return a
        }
    }
}
