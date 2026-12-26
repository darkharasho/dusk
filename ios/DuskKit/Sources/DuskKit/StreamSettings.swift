import Foundation

/// What to ask a host to stream, and how.
///
/// Pure arithmetic over a size, a frame rate and how far away the host is.
/// Separate from everything that talks to one so the two numbers most worth
/// arguing about — the resolution and the bitrate — can be checked without a
/// network.
public struct StreamSettings: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public let fps: UInt32
    /// Kilobits per second, as the host's launch query counts them.
    public let bitrateKbps: UInt32
    /// Which codecs the host may choose from.
    public let videoFormats: VideoFormats

    public init(
        width: UInt32, height: UInt32, fps: UInt32, bitrateKbps: UInt32,
        videoFormats: VideoFormats
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.videoFormats = videoFormats
    }

    /// How a host is reached, which is what decides the bitrate ceiling.
    ///
    /// Not a measurement of bandwidth — nothing here measures bandwidth, and
    /// a client that guessed would guess wrong on somebody's hotel Wi-Fi.
    /// It is the difference between a link that will take 80 Mbps and one
    /// that should not be asked for more than a fraction of it.
    public enum Network: Sendable, Equatable {
        /// The same network, reached directly. What the grid finds by
        /// Bonjour.
        case local
        /// Through a tunnel, or far enough away that the round trip says so.
        /// Dusk's remote story is the owner's own VPN, which is usually fine
        /// and occasionally a phone's cellular connection.
        case remote

        /// Which one a probe's round trip and the route look like.
        ///
        /// A tunnel is remote whatever its latency: a VPN hop over the same
        /// Wi-Fi is fast and still has a router in the middle re-framing
        /// every packet. Beyond that, 15 ms is the line — a LAN is 0–3 ms,
        /// and anything above this is either a long way away or congested,
        /// and in both cases 80 Mbps is a mistake.
        public static func seen(rttMs: UInt32, throughTunnel: Bool) -> Network {
            if throughTunnel || rttMs > 15 { .remote } else { .local }
        }
    }

    /// Which codecs to offer, as moonlight-common-c's mask.
    ///
    /// A set rather than a single choice because the host picks: it is told
    /// everything this device can decode and answers with one. HEVC first is
    /// not an ordering in the mask — the host decides — but offering both is
    /// what makes the fallback automatic rather than something Dusk has to
    /// retry.
    public struct VideoFormats: OptionSet, Sendable, Equatable {
        public let rawValue: Int32
        public init(rawValue: Int32) { self.rawValue = rawValue }

        /// `VIDEO_FORMAT_H264`, which every host and every device can do.
        public static let h264 = VideoFormats(rawValue: 0x0000_0001)
        /// `VIDEO_FORMAT_H265`. Half the bitrate for the same picture, and
        /// every device Dusk runs on decodes it in hardware — an A9 and
        /// later, which is every device that can run iOS 17.
        public static let hevc = VideoFormats(rawValue: 0x0000_0100)

        /// What Dusk offers: HEVC, with H.264 underneath it.
        ///
        /// Deliberately not 10-bit or 4:4:4. HDR on a stream of someone's
        /// desktop buys nothing and costs a colour-management problem, and
        /// 4:4:4 doubles the bitrate for text that is already legible.
        public static let duskDefault: VideoFormats = [.hevc, .h264]
    }

    /// The largest picture H.264 can carry, per side.
    ///
    /// Level 6.2's 8192x4320 is the paper limit; what actually decodes on an
    /// Apple device is 4096 either way, and above that HEVC is the only
    /// offer worth making.
    static let h264Limit: UInt32 = 4096

    /// Which codecs to offer, given what the host answered with.
    ///
    /// The one place a measured encoder bug turns into a decision. An AMD
    /// card on Linux encodes HEVC in macroblocks of 64x16 and *sends* the
    /// padding, so a picture whose width is not a multiple of 64 or whose
    /// height is not a multiple of 16 arrives with a green band down its
    /// right edge and along its bottom. H.264 on the same card is clean at
    /// any size.
    ///
    /// So: a host that answered with a size that needs no padding gets both
    /// codecs, and so does a host that said it runs Windows or macOS, where
    /// the bug is not. Anything else — including a host that said nothing,
    /// which is what the 1920x1080 fallback is — is offered H.264 alone.
    /// Half the bitrate for the same picture is a real cost and a green
    /// border is not a picture at all.
    ///
    /// Above what H.264 can decode, HEVC stays whatever the alignment says:
    /// a stream H.264 cannot carry is not a fallback.
    public static func formats(
        forAnswered size: (width: UInt32, height: UInt32), hostOS: String?
    ) -> VideoFormats {
        if size.width > h264Limit || size.height > h264Limit { return .duskDefault }
        if EncoderSize.isAligned(width: size.width, height: size.height) { return .duskDefault }
        switch hostOS?.lowercased() {
        case "windows", "macos": return .duskDefault
        default: return [.h264]
        }
    }

    /// The settings to ask for, given what the host said it can stream and
    /// what this device is.
    ///
    /// `size` is what the host answered `dusk_host_screen` with — not the
    /// panel — because that is what will actually be encoded. Asking for the
    /// panel's size when the host said it can only do its own monitor gets a
    /// stream the monitor's shape, scaled twice.
    public static func forStream(
        size: (width: UInt32, height: UInt32),
        fps: UInt32 = 60,
        network: Network = .local,
        videoFormats: VideoFormats = .duskDefault
    ) -> StreamSettings {
        StreamSettings(
            width: size.width,
            height: size.height,
            fps: fps,
            bitrateKbps: bitrate(width: size.width, height: size.height, fps: fps, network: network),
            videoFormats: videoFormats)
    }

    /// A default bitrate for a size and a frame rate.
    ///
    /// The reference points are moonlight-qt's, which are measured rather
    /// than derived: 720p60 at 10 Mbps, 1080p60 at 20, 1440p60 at 40, 4K60
    /// at 80. In between, bitrate goes with pixel count, which is close
    /// enough for sizes nobody tabulated — and a phone's 2388×1668 is
    /// exactly such a size, which is the whole reason this interpolates
    /// instead of looking up.
    ///
    /// Frame rate scales it sub-linearly: twice the frames is not twice the
    /// data, because consecutive frames are more alike the closer together
    /// they are. The 0.75 exponent is moonlight-qt's too.
    ///
    /// On a remote link the result is capped rather than recomputed. The cap
    /// is what keeps a stream over a VPN from asking for more than the link
    /// will carry and arriving as a slideshow; the shape of the curve below
    /// it is still right.
    public static func bitrate(
        width: UInt32, height: UInt32, fps: UInt32, network: Network
    ) -> UInt32 {
        let pixels = Double(width) * Double(height)
        guard pixels > 0, fps > 0 else { return 10_000 }

        // 1080p60 = 20 Mbps is the anchor; everything else is that, scaled.
        let reference = 1920.0 * 1080.0
        let scaled = 20_000.0 * (pixels / reference) * pow(Double(fps) / 60.0, 0.75)

        // Sanity rails. The floor is not politeness: a desktop at 2 Mbps is
        // unreadable text, which is the one thing this is for. The ceiling
        // is where more bits stop being visible on a panel this size.
        let ceiling: Double =
            switch network {
            case .local: 80_000
            case .remote: 15_000
            }
        return UInt32(min(max(scaled, 5_000), ceiling).rounded())
    }
}

/// This device's panel, in the units a host needs, held landscape.
///
/// Why landscape: a desktop is wider than it is tall, the stream view is
/// locked landscape, and `UIScreen.nativeBounds` reports portrait however
/// the device is held. ``DeviceScreen/nativePixels`` already swaps them;
/// this restates the reason next to the thing that depends on it.
extension StreamSettings {
    /// What to tell a host about this device's screen.
    ///
    /// Real pixels, long edge first. `UIScreen.bounds` is points: an iPhone
    /// 15 Pro's 1179×2556 panel reports as 393×852, and a host told 393×852
    /// streams a picture a tenth of the size of the screen it is going to.
    public static var devicePanel: (width: UInt32, height: UInt32) {
        DeviceScreen.nativePixels
    }
}
