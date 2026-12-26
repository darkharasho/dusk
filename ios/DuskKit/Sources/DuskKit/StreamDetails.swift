import Foundation

/// What a stream is actually doing, in four lines somebody can photograph.
///
/// # Why this exists
///
/// A session on a Windows host produced twelve seconds of video and not one
/// input event — its log's last input was the host's own nudge at session
/// start. From the phone there was nothing to look at: the picture was
/// there, so by every signal the screen offered, it was working.
///
/// These are the four facts that would have told the story apart. Whether
/// the connection ever started. What size and codec actually arrived, which
/// is the difference between a host that resized its display and one that
/// padded 800x600. How many input events went out. And what the streaming
/// library said about the last one that failed: -2 is its "the input stream
/// is not up", which is exactly what a blocked audio start would produce,
/// because the input stream is started after the audio one.
///
/// # What must never be in it
///
/// No address, no machine name, no identity, no session key. A screenshot of
/// this is meant to be something anyone can send to anyone, and the moment
/// it carries a network it stops being that. Everything here is a number, a
/// codec name, or a word.
public struct StreamDetails: Sendable, Equatable {
    /// What the host said it would stream at.
    public var width: UInt32 = 0
    public var height: UInt32 = 0
    /// Which codecs were offered, before the host has chosen.
    public var offered: StreamSettings.VideoFormats = []
    /// Which one it chose, once a frame has been set up.
    public var codec: Codec?
    /// Whether the streaming library reported the connection as started.
    public var connectionStarted = false
    /// How many input events the library accepted.
    public var inputAccepted = 0
    /// How many it refused.
    public var inputRefused = 0
    /// What it said about the last one it refused.
    public var lastRefusal: Int32?

    public init() {}

    /// A codec, as the stream's own mask names it.
    public enum Codec: Sendable, Equatable {
        case h264
        case hevc
        /// Something Dusk never offers, which is a host doing as it pleases.
        case other

        /// From moonlight-common-c's `VIDEO_FORMAT_*`.
        public init?(mask: Int32) {
            switch mask {
            case 0: return nil
            case let m where m & 0x0000_00FF != 0: self = .h264
            case let m where m & 0x0000_FF00 != 0: self = .hevc
            default: self = .other
            }
        }

        public var name: String {
            switch self {
            case .h264: "H.264"
            case .hevc: "HEVC"
            case .other: "something else"
            }
        }
    }

    /// The whole panel, one fact per line.
    public var text: String {
        [
            "Picture   \(pictureLine)",
            "Codec     \(codecLine)",
            "Stream    \(connectionStarted ? "started" : "not started")",
            "Input     \(inputLine)",
        ].joined(separator: "\n")
    }

    private var pictureLine: String {
        width > 0 && height > 0 ? "\(width) x \(height)" : "not agreed yet"
    }

    private var codecLine: String {
        if let codec { return codec.name }
        if offered.isEmpty { return "not chosen yet" }
        var names: [String] = []
        if offered.contains(.hevc) { names.append("HEVC") }
        if offered.contains(.h264) { names.append("H.264") }
        return "offered \(names.joined(separator: " or "))"
    }

    /// Whether input is getting through, and the evidence either way.
    private var inputLine: String {
        if inputAccepted == 0 && inputRefused == 0 {
            return "nothing sent yet"
        }
        var parts: [String] = []
        parts.append(inputRefused == 0 ? "working" : "not getting through")
        parts.append("\(inputAccepted) sent")
        if inputRefused > 0 {
            parts.append("\(inputRefused) refused")
        }
        if let lastRefusal {
            parts.append("last answer \(lastRefusal)")
        }
        return parts.joined(separator: " · ")
    }
}
