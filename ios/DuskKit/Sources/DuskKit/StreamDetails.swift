import Foundation

/// What a stream is actually doing, in seven lines somebody can photograph.
///
/// # Why this exists
///
/// A session on a Windows host produced twelve seconds of video and not one
/// input event — its log's last input was the host's own nudge at session
/// start. From the phone there was nothing to look at: the picture was
/// there, so by every signal the screen offered, it was working.
///
/// Then it happened again with a *finger*, on a real device, and neither
/// tapping nor dragging did anything — which ruled out the pointer work
/// and left one question nothing on the screen could answer: did the touch
/// never happen, or did it happen and the wire refuse it?
///
/// These are the facts that tell those apart. Whether the connection
/// started. What size and codec actually arrived, which is a host that
/// resized its display against one that padded 800x600. How many fingers
/// landed, and how many events the library then took. What it said about
/// the last one it would not take: -2 is "the input stream is not up".
/// And whether the sound started, because the library starts video, then
/// audio, then input — so an audio start that blocked would look exactly
/// like this.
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
    /// The last stage the streaming library said it had begun, in its own
    /// words, and whether it then said it had finished.
    ///
    /// The line that separates the two readings of a session with a
    /// picture, no sound and no pointer. The library starts its streams in
    /// order — control, video, audio, input — and reports each one
    /// starting and completing. A stage that started and never completed
    /// names the thing that is stuck. "audio stream establishment" still
    /// going after ten seconds is `ArInit` blocked; "input stream
    /// establishment" is something else entirely.
    public var stage: String?
    public var stageFinished = false
    /// How long ago that stage began. A number is what makes "still going"
    /// mean something.
    public var stageSeconds: Double = 0
    /// How many fingers have landed on the picture.
    ///
    /// Counted in the view, before anything decides what the touch meant.
    /// With `inputOffered` it answers the question a real device could not
    /// be asked: a finger that did nothing, or a finger that never
    /// arrived?
    public var touchesSeen = 0
    /// How many events reached the input path at all.
    public var inputOffered = 0
    /// How many the library accepted.
    public var inputAccepted = 0
    /// How many it refused.
    public var inputRefused = 0
    /// What it said about the last one it refused.
    public var lastRefusal: Int32?
    /// Whether the audio device is open and playing.
    ///
    /// Here because of what it would have ruled out. The library starts
    /// video, then audio, then input, so an audio start that blocked would
    /// be a picture with no input — and nothing on the screen said whether
    /// the sound had started either.
    public var audioStarted = false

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
    ///
    /// Seven, and the last two say "no" rather than going quiet: a line that
    /// disappears when the answer is bad is a line that tells you nothing
    /// in exactly the case it exists for.
    public var text: String {
        [
            "Picture   \(pictureLine)",
            "Codec     \(codecLine)",
            "Stream    \(connectionStarted ? "started" : "not started")",
            "Stage     \(stageLine)",
            "Touches   \(touchesSeen) seen",
            "Input     \(inputLine)",
            "Audio     \(audioStarted ? "started" : "not started")",
        ].joined(separator: "\n")
    }

    /// The last stage, and whether it is still going.
    private var stageLine: String {
        guard let stage else { return "none yet" }
        if stageFinished { return "\(stage) · finished" }
        return "\(stage) · \(Int(stageSeconds.rounded()))s, not finished"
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
    ///
    /// "Up" is claimed only on evidence — something was sent and the
    /// library took it. Nothing sent yet reads as *not* up, because that is
    /// what it is: no event has ever made it to the wire. Saying "unknown"
    /// there would be the comfortable answer and the useless one.
    private var inputLine: String {
        var parts: [String] = [inputAccepted > 0 ? "up" : "not up"]
        parts.append("\(inputAccepted) sent")
        if inputOffered > inputAccepted {
            // The gap is what a finger produced and the wire did not take.
            parts.append("\(inputOffered - inputAccepted) not sent")
        }
        if let lastRefusal {
            parts.append("last answer \(lastRefusal)")
        }
        return parts.joined(separator: " · ")
    }
}
