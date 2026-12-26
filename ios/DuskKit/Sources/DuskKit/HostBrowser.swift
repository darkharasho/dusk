import Foundation
import Network
import os

/// Finds Sunshine hosts on the network.
///
/// # Why not the Rust `discovery` module
///
/// The desktop browses mDNS with `mdns-sd`, which opens raw multicast
/// sockets. On iOS that needs `com.apple.developer.networking.multicast` —
/// an entitlement Apple grants by application, with a review. Bonjour
/// through `NWBrowser` needs no entitlement at all and finds exactly the
/// same hosts, because Sunshine advertises an ordinary Bonjour service.
///
/// So the service type is shared with the Rust side and nothing else is.
/// `_nvstream._tcp` is what Moonlight browses for, so this finds the
/// machines Moonlight would.
///
/// # What it does not do
///
/// Resolve. A browse result carries an endpoint, not an address, and
/// `NWBrowser` will not hand over a resolved host and port. Getting one
/// means opening an `NWConnection` to the endpoint and reading
/// `currentPath`, which is what ``resolve(_:)`` does. Multicast rarely
/// survives a VPN hop, so a manual address book is a peer of this, not a
/// fallback — the same conclusion the desktop reached.
public actor HostBrowser {
    /// The GameStream service type, the same one the desktop browses for.
    public static let serviceType = "_nvstream._tcp"

    /// A machine seen advertising, before anyone has asked it anything.
    public struct Found: Sendable, Hashable {
        /// The name Bonjour advertises, which is usually the machine's.
        public let name: String
        /// Kept so it can be resolved; `NWBrowser` gives nothing finer.
        public let endpoint: NWEndpoint
    }

    private var browser: NWBrowser?
    private var continuation: AsyncStream<[Found]>.Continuation?

    public init() {}

    /// Everything currently advertising, re-sent whenever the set changes.
    ///
    /// A stream rather than a callback so a SwiftUI view can `for await` it
    /// and cancellation unwinds the browser with the task.
    public func hosts() -> AsyncStream<[Found]> {
        AsyncStream { continuation in
            let parameters = NWParameters()
            // Sunshine advertises over IPv4 and IPv6; taking both and letting
            // the resolve pick is less brittle than preferring one here.
            parameters.includePeerToPeer = false

            let browser = NWBrowser(
                for: .bonjour(type: Self.serviceType, domain: nil),
                using: parameters)

            browser.browseResultsChangedHandler = { results, _ in
                let found = results.compactMap { result -> Found? in
                    guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                    return Found(name: name, endpoint: result.endpoint)
                }
                continuation.yield(found.sorted { $0.name < $1.name })
            }

            browser.stateUpdateHandler = { state in
                // A browser that cannot start is not an empty network, and
                // saying "no machines" would be a lie. End the stream so the
                // caller can tell the difference.
                if case .failed = state { continuation.finish() }
            }

            continuation.onTermination = { _ in browser.cancel() }
            browser.start(queue: .global(qos: .utility))

            self.hold(browser: browser, continuation: continuation)
        }
    }

    private func hold(browser: NWBrowser, continuation: AsyncStream<[Found]>.Continuation) {
        self.browser = browser
        self.continuation = continuation
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        continuation?.finish()
        continuation = nil
    }

    /// Turn a browse result into something Dusk can probe.
    ///
    /// Opens a connection far enough to learn the address and drops it. The
    /// port Bonjour advertises is Sunshine's HTTPS port, not the plain one,
    /// so only the address is taken and the caller says which port it wants
    /// — the desktop makes the same assumption.
    public func resolve(_ found: Found, timeout: Duration = .seconds(3)) async -> String? {
        let connection = NWConnection(to: found.endpoint, using: .tcp)
        defer { connection.cancel() }

        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    let finish: @Sendable (String?) -> Void = { address in
                        let alreadyDone = resumed.withLock { done -> Bool in
                            defer { done = true }
                            return done
                        }
                        if !alreadyDone { continuation.resume(returning: address) }
                    }
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            finish(Self.address(of: connection.currentPath?.remoteEndpoint))
                        case .failed, .cancelled:
                            finish(nil)
                        default:
                            break
                        }
                    }
                    connection.start(queue: .global(qos: .utility))
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// The address out of a resolved endpoint, without its port or scope.
    ///
    /// Both families arrive scoped when the connection was bound to an
    /// interface — `fe80::1%en0`, and on a plain LAN `192.168.50.33%en1`.
    /// The suffix has to go either way: it means nothing to another process,
    /// and a URL cannot carry it. Found the hard way — a scoped IPv4 address
    /// reaches reqwest as "invalid international domain name", so every host
    /// on the network read as offline.
    static func address(of endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let v4):
            return Self.unscoped("\(v4)")
        case .ipv6(let v6):
            return Self.unscoped("\(v6)")
        case .name(let name, _):
            return name
        @unknown default:
            return nil
        }
    }

    /// Drop a trailing `%interface` from an address.
    private static func unscoped(_ address: String) -> String? {
        address.split(separator: "%").first.map(String.init)
    }
}
