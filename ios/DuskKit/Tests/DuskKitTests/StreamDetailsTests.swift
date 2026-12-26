import Foundation
import Testing

@testable import DuskKit

/// The seven lines that have to tell a working stream from a broken one.
///
/// Worth tests rather than a glance because of what they are for: a
/// photograph of this panel is meant to be the whole of a bug report, which
/// means it has to be readable by somebody who has never seen the code and
/// safe to send to somebody who should not see the network.
@Suite("What a stream is doing")
struct StreamDetailsTests {

    private func working() -> StreamDetails {
        var details = StreamDetails()
        details.width = 2240
        details.height = 1200
        details.codec = .hevc
        details.connectionStarted = true
        details.stage = "input stream establishment"
        details.stageFinished = true
        details.touchesSeen = 58
        details.inputOffered = 134
        details.inputAccepted = 134
        details.audioStarted = true
        return details
    }

    @Test("A working stream says so in seven lines")
    func aWorkingStream() {
        let text = working().text
        #expect(text.contains("2240 x 1200"))
        #expect(text.contains("HEVC"))
        #expect(text.contains("started"))
        #expect(text.contains("134 sent"))
        #expect(text.contains("58 seen"))
        #expect(text.contains("up · 134 sent"))
        #expect(text.contains("Audio     started"))
        #expect(text.contains("input stream establishment · finished"))
        #expect(text.split(separator: "\n").count == 7)
    }

    @Test("A stage that started and never finished names what is stuck")
    func aStuckStage() {
        // The line that separates the two readings of a session with a
        // picture, no sound and no pointer. The library starts control,
        // video, audio, then input, and reports each one both ways.
        var details = StreamDetails()
        details.stage = "audio stream establishment"
        details.stageFinished = false
        details.stageSeconds = 12.4
        #expect(details.text.contains("audio stream establishment · 12s, not finished"))

        // Which is a different machine's fault from this one.
        details.stage = "input stream establishment"
        details.stageSeconds = 9
        #expect(details.text.contains("input stream establishment · 9s, not finished"))

        // And one that finished says so without a clock, because the
        // number only means something while it is still running.
        details.stageFinished = true
        #expect(details.text.contains("input stream establishment · finished"))
        #expect(!details.text.contains("9s"))
    }

    @Test("The session that produced this bug reads as broken")
    func theWindowsSession() {
        // What the Windows host produced: twelve seconds of video and not
        // one input event. The picture was there, so every other signal
        // said it was working.
        var details = StreamDetails()
        details.width = 800
        details.height = 600
        details.codec = .h264
        details.connectionStarted = true
        // Twelve seconds into an audio stage that never completed, which
        // is what a blocked ArInit looks like from the outside.
        details.stage = "audio stream establishment"
        details.stageSeconds = 12
        details.touchesSeen = 40
        details.inputOffered = 40
        details.inputRefused = 40
        // -2 from the streaming library is "the input stream is not up",
        // which is what a blocked audio start would give.
        details.lastRefusal = -2

        let text = details.text
        #expect(text.contains("not up"))
        // The two halves side by side: forty fingers, nothing sent. That
        // is a working finger and a wire that is not there.
        #expect(text.contains("40 seen"))
        #expect(text.contains("40 not sent"))
        #expect(text.contains("last answer -2"))
        // And the other half of the same session: a host that never resized
        // its display, which the size line shows at a glance.
        #expect(text.contains("800 x 600"))
        // And the stage line says which half of the connection is stuck.
        #expect(text.contains("audio stream establishment · 12s, not finished"))
    }

    @Test("Nothing yet reads as nothing yet, not as a failure")
    func beforeAnythingHappens() {
        let text = StreamDetails().text
        #expect(text.contains("not agreed yet"))
        #expect(text.contains("not chosen yet"))
        #expect(text.contains("Stream    not started"))
        #expect(text.contains("Stage     none yet"))
        #expect(text.contains("0 seen"))
        #expect(text.contains("not up · 0 sent"))
        #expect(text.contains("Audio     not started"))
    }

    @Test("Before the host chooses, the offer is shown")
    func whatWasOffered() {
        var details = StreamDetails()
        details.offered = .duskDefault
        #expect(details.text.contains("offered HEVC or H.264"))
        details.offered = [.h264]
        #expect(details.text.contains("offered H.264"))
        #expect(!details.text.contains("HEVC"))
        // And the host's answer wins once there is one.
        details.codec = .hevc
        #expect(details.text.contains("HEVC"))
        #expect(!details.text.contains("offered"))
    }

    @Test("A codec comes from the mask the stream uses")
    func codecsFromTheMask() {
        #expect(StreamDetails.Codec(mask: 0) == nil)
        #expect(StreamDetails.Codec(mask: 0x0000_0001) == .h264)
        #expect(StreamDetails.Codec(mask: 0x0000_0100) == .hevc)
        // 10-bit HEVC, which Dusk never offers but a host could answer with.
        #expect(StreamDetails.Codec(mask: 0x0000_0200) == .hevc)
        #expect(StreamDetails.Codec(mask: 0x0100_0000) == .other)
    }

    @Test("Input that mostly works but refused some says both")
    func partialInput() {
        var details = working()
        details.inputOffered = 137
        details.inputRefused = 3
        details.lastRefusal = -1
        let text = details.text
        #expect(text.contains("134 sent"))
        #expect(text.contains("3 not sent"))
        #expect(text.contains("last answer -1"))
    }

    // --------------------------------------------------- what must not be

    @Test("Nothing in it is a network, a machine or a secret")
    func nothingPrivate() {
        // A screenshot of this is meant to be something anyone can send to
        // anyone. Everything in it is a number, a codec name or a word.
        var details = working()
        details.lastRefusal = -2
        details.inputRefused = 1
        let text = details.text

        // No address shape, in either family.
        #expect(text.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression) == nil)
        #expect(!text.contains("::"))
        // No long run of hex, which is what a key or a certificate looks
        // like.
        #expect(text.range(of: #"[0-9a-fA-F]{12,}"#, options: .regularExpression) == nil)
        // And every line is one of the seven it is allowed to be.
        for line in text.split(separator: "\n") {
            #expect(
                ["Picture", "Codec", "Stream", "Stage", "Touches", "Input", "Audio"].contains {
                    line.hasPrefix($0)
                },
                "unexpected line: \(line)")
        }
    }
}
