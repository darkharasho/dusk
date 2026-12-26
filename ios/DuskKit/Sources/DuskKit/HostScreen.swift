import CDuskFFI
import Foundation

#if canImport(UIKit)
    import UIKit
#endif

/// What size a host will stream at, for a client of a given screen.
public struct HostScreen: Codable, Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    /// How many screens the stream can be switched between, if the host said.
    public let displays: UInt32?
    /// Which OS the host runs, if it named one Dusk knows.
    public let os: String?

    public var aspectRatio: Double {
        height == 0 ? 0 : Double(width) / Double(height)
    }
}

/// This device's screen, in the units the host needs.
///
/// # Why real pixels
///
/// `UIScreen.bounds` is in points — 1179×2556 of pixels on an iPhone 15 Pro
/// reports as 393×852. Telling a host 393×852 would get a stream the host
/// scaled to a tenth of the panel. `nativeBounds` is the panel, which is
/// what a virtual display should be asked to match.
///
/// Reported landscape-first (wide before tall), because a desktop being
/// streamed is wider than it is tall and `nativeBounds` is always portrait
/// regardless of how the device is held.
public enum DeviceScreen {
    /// The panel in real pixels, widest dimension first.
    public static var nativePixels: (width: UInt32, height: UInt32) {
        #if canImport(UIKit)
            let native = UIScreen.main.nativeBounds
            let long = UInt32(max(native.width, native.height))
            let short = UInt32(min(native.width, native.height))
            return (long, short)
        #else
            // On a Mac this is only reached from tests; there is no single
            // "device screen" to speak of, and guessing one would be worse
            // than saying nothing.
            return (0, 0)
        #endif
    }
}

extension Dusk {
    /// Ask a host what size it will stream at for a screen this size.
    ///
    /// This is the one that matters for remote desktop: a host streaming a
    /// virtual display answers with the closest size its display can do, so
    /// the stream arrives the shape of the device rather than letterboxed
    /// into it.
    ///
    /// Pass `nil` to ask what the host would stream by default.
    ///
    /// Asks the **Dusk** on the host, not Sunshine, so a host without Dusk
    /// cannot answer and this throws saying so.
    public func hostScreen(
        _ address: String,
        fitting screen: (width: UInt32, height: UInt32)? = DeviceScreen.nativePixels
    ) throws -> HostScreen {
        let (w, h) = screen ?? (0, 0)
        return try decode(
            HostScreen.self, from: address.withCString { dusk_host_screen($0, w, h) })
    }
}
