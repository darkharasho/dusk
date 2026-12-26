import Foundation
import Testing

@testable import DuskKit

/// The stream, in the parts that can be checked without one.
///
/// Three subjects, and each is here because getting it wrong is invisible
/// until someone is holding a phone in front of a desktop: what gets asked
/// for, what a touch means, and what order the states may change in.
@Suite("Streaming")
struct StreamingTests {

    // ------------------------------------------------------------ settings

    @Test("A stream is asked for at the size the host said, not the panel's")
    func askedAtTheHostsSize() {
        // The host answered 2384x1668 to an iPad asking for 2388x1668 — a
        // real measurement from docs/ios.md. What is asked for is the
        // host's number: asking for the panel's would get a picture the
        // host scaled twice.
        let settings = StreamSettings.forStream(size: (2384, 1668))
        #expect(settings.width == 2384)
        #expect(settings.height == 1668)
        #expect(settings.fps == 60)
    }

    @Test("Both codecs are offered so the fallback needs no retry")
    func bothCodecsAreOffered() {
        let formats = StreamSettings.VideoFormats.duskDefault
        #expect(formats.contains(.hevc))
        #expect(formats.contains(.h264))
        // Not 10-bit and not 4:4:4: HDR on somebody's desktop buys nothing
        // and 4:4:4 doubles the bitrate for text that is already legible.
        #expect(formats.rawValue == 0x0000_0101)
    }

    @Test("The bitrate follows the pixels and the frame rate")
    func bitrateFollowsTheSize() {
        // The anchor, which is moonlight-qt's measured number.
        #expect(StreamSettings.bitrate(width: 1920, height: 1080, fps: 60, network: .local) == 20_000)
        // Half the pixels, half the bitrate.
        let halfPixels = StreamSettings.bitrate(width: 1920, height: 540, fps: 60, network: .local)
        #expect(halfPixels == 10_000)
        // Half the frames is more than half the data, because consecutive
        // frames are more alike the closer together they are.
        let halfRate = StreamSettings.bitrate(width: 1920, height: 1080, fps: 30, network: .local)
        #expect(halfRate > 10_000 && halfRate < 20_000)
    }

    @Test("A remote link is capped rather than asked for a LAN's bitrate")
    func remoteIsCapped() {
        let lan = StreamSettings.bitrate(width: 3840, height: 2160, fps: 60, network: .local)
        let vpn = StreamSettings.bitrate(width: 3840, height: 2160, fps: 60, network: .remote)
        #expect(lan == 80_000)
        #expect(vpn == 15_000)
    }

    @Test("A desktop never gets a bitrate too low to read text at")
    func thereIsAFloor() {
        // The floor is not politeness: this feature is for reading a
        // desktop, and a desktop at 2 Mbps is unreadable text.
        #expect(StreamSettings.bitrate(width: 640, height: 480, fps: 30, network: .local) == 5_000)
        // And a nonsensical size does not produce a nonsensical answer.
        #expect(StreamSettings.bitrate(width: 0, height: 0, fps: 60, network: .local) == 10_000)
    }

    @Test("A host on this network keeps a LAN's bitrate however slowly it answered")
    func theAddressDecidesNotTheHandshake() {
        // The bug this replaced: `rttMs` times a whole HTTPS request with a
        // fresh TLS handshake over Wi-Fi, so 90 ms is an ordinary LAN
        // reading and every host on the network was capped at 15 Mbps.
        #expect(StreamSettings.Network.seen(address: "192.168.1.50", rttMs: 90) == .local)
        #expect(StreamSettings.Network.seen(address: "10.0.0.4", rttMs: 2) == .local)
        // A tunnel is remote however fast it is.
        #expect(StreamSettings.Network.seen(address: "100.84.3.9", rttMs: 1) == .remote)
        // And a link that really is slow is still remote.
        #expect(StreamSettings.Network.seen(address: "192.168.1.50", rttMs: 400) == .remote)
    }

    // ------------------------------------------------------- the request

    @Test("A stream request carries this device's identity and the host's certificate")
    func theRequestCarriesTheIdentityAndThePin() throws {
        let identity = Identity(certPem: "CERT", keyPem: "KEY", uniqueID: "0123456789ABCDEF")
        let target = StreamTarget(
            address: "192.168.1.50", identity: identity, serverCertPem: "HOSTCERT")
        let json = try Dusk.requestJSON(
            target, StreamSettings.forStream(size: (1920, 1080)), extraQuery: "&corever=1")
        let fields = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])

        #expect(fields["address"] as? String == "192.168.1.50")
        #expect(fields["certPem"] as? String == "CERT")
        #expect(fields["uniqueId"] as? String == "0123456789ABCDEF")
        // The pinned certificate: without it a session — the one request
        // that carries a key — would be started against whatever answers.
        #expect(fields["serverCertPem"] as? String == "HOSTCERT")
        // Empty app id, so the bridge looks the desktop up in the host's own
        // list rather than trusting a number that differs per machine.
        #expect(fields["appId"] as? String == "")
        // On: for Sunshine this is the flag that asks the host to resize
        // the display it is capturing, and without it a Windows host
        // captured 800x600 and padded it into the stream.
        #expect(fields["sops"] as? Bool == true)
        #expect(fields["extraQuery"] as? String == "&corever=1")
    }

    @Test("A host that was never paired with has nothing to pin")
    func noCertificateMeansNoPin() throws {
        let identity = Identity(certPem: "CERT", keyPem: "KEY", uniqueID: "AB")
        let json = try Dusk.requestJSON(
            StreamTarget(address: "10.0.0.1", identity: identity),
            StreamSettings.forStream(size: (1920, 1080)))
        let fields = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(fields["serverCertPem"] == nil)
    }

    @Test("A session's key decodes to sixteen bytes and never prints itself")
    func theKeyStaysOutOfDescriptions() throws {
        let json = """
            {"resumed":false,"rtspSessionUrl":"rtsp://h:48010","appVersion":"7.1.431.-1",
             "gfeVersion":null,"serverCodecModeSupport":0,
             "riKey":"00112233445566778899aabbccddeeff","riKeyId":7,
             "width":1920,"height":1080,"fps":60,"audioConfiguration":13258242}
            """
        let session = try JSONDecoder().decode(StreamSession.self, from: Data(json.utf8))
        #expect(session.riKeyBytes?.count == 16)
        #expect(session.riKeyBytes?.first == 0x00)
        #expect(session.riKeyBytes?.last == 0xff)
        // A stray interpolation must not put the session key in a log.
        #expect(!"\(session)".contains("00112233"))
        #expect("\(session)".contains("redacted"))
    }

    @Test("A key that is not a key decodes to nothing rather than to rubbish")
    func ashortKeyIsNil() throws {
        let json = """
            {"resumed":true,"rtspSessionUrl":null,"appVersion":"7","gfeVersion":null,
             "serverCodecModeSupport":0,"riKey":"abcd","riKeyId":1,
             "width":1,"height":1,"fps":60,"audioConfiguration":1}
            """
        let session = try JSONDecoder().decode(StreamSession.self, from: Data(json.utf8))
        #expect(session.riKeyBytes == nil)
        #expect(session.resumed)
    }

    // --------------------------------------------------------- the trackpad

    /// One finger at a place, for brevity below.
    private func at(_ x: Double, _ y: Double) -> [Trackpad.Point] {
        [Trackpad.Point(x: x, y: y)]
    }

    @Test("One finger moves the pointer and does not click on the way")
    func oneFingerMoves() {
        var pad = Trackpad()
        #expect(pad.began(at(100, 100)).isEmpty)
        #expect(pad.moved(at(110, 120)) == [.move(dx: 10, dy: 20)])
        // Travelled, so lifting is not a tap.
        #expect(pad.ended(remaining: []).isEmpty)
    }

    @Test("A tap is a left click")
    func aTapIsALeftClick() {
        var pad = Trackpad()
        _ = pad.began(at(50, 50))
        // Within the slop, so still a tap: a finger that wanders a
        // millimetre was a tap, and treating it as a drag of nothing is how
        // a tap stops working for anyone with unsteady hands.
        _ = pad.moved(at(52, 51))
        #expect(pad.ended(remaining: []) == [.click(.left)])
    }

    @Test("Two fingers tapping together are a right click")
    func twoFingersAreARightClick() {
        var pad = Trackpad()
        let two = [Trackpad.Point(x: 50, y: 50), Trackpad.Point(x: 70, y: 50)]
        _ = pad.began(two)
        // One finger leaves a frame before the other, which is what really
        // happens. The peak count is what decides, so this is still a right
        // click rather than becoming a left one.
        let afterFirstLift = pad.ended(remaining: [two[1]])
        #expect(afterFirstLift == [.click(.right)])
        #expect(pad.ended(remaining: []).isEmpty)
    }

    @Test("Two fingers dragging scroll, and do not move the pointer")
    func twoFingersScroll() {
        var pad = Trackpad()
        let two = [Trackpad.Point(x: 50, y: 100), Trackpad.Point(x: 70, y: 100)]
        _ = pad.began(two)
        let events = pad.moved([Trackpad.Point(x: 50, y: 90), Trackpad.Point(x: 70, y: 90)])
        // Scrolling only. A two-finger gesture that also moved the pointer
        // would scroll whatever the pointer drifted onto.
        #expect(events == [.scroll(amount: -100)])
        #expect(!events.contains { if case .move = $0 { true } else { false } })
        // Travelled far enough not to be a tap, so no right click on lift.
        #expect(pad.ended(remaining: []).isEmpty)
    }

    @Test("Hold then drag holds the button down for the whole of it")
    func holdThenDrag() {
        var pad = Trackpad()
        _ = pad.began(at(100, 100))
        #expect(pad.heldLongEnough() == [.press(.left)])
        #expect(pad.isDragging)
        #expect(pad.moved(at(140, 100)) == [.move(dx: 40, dy: 0)])
        #expect(pad.ended(remaining: []) == [.release(.left)])
        #expect(!pad.isDragging)
    }

    @Test("A hold that became a swipe is a swipe")
    func aHoldThatMovedIsNotADrag() {
        var pad = Trackpad()
        _ = pad.began(at(100, 100))
        _ = pad.moved(at(200, 100))
        // The timer still fires; it must come to nothing, or every swipe
        // ends up dragging whatever was under the pointer.
        #expect(pad.heldLongEnough().isEmpty)
        #expect(!pad.isDragging)
    }

    @Test("A drag interrupted by the system puts the button back up")
    func aCancelledDragReleases() {
        var pad = Trackpad()
        _ = pad.began(at(10, 10))
        _ = pad.heldLongEnough()
        // A phone call arriving must not leave the host's left button held
        // down for the rest of the session.
        #expect(pad.cancelled() == [.release(.left)])
    }

    @Test("The pointer travels the same distance on a host of any size")
    func travelIsScaledToTheHost() {
        // A view 1194 points wide against a 2388-pixel host: one point of
        // finger is two pixels of pointer, so a finger crossing the screen
        // crosses the desktop.
        let scale = Trackpad.Scale(
            viewSize: (width: 1194, height: 834), hostSize: (width: 2388, height: 1668))
        var pad = Trackpad(scale: scale)
        _ = pad.began(at(0, 0))
        #expect(pad.moved(at(100, 50)) == [.move(dx: 200, dy: 100)])
    }

    @Test("A move too small to be a pixel is remembered rather than lost")
    func subPixelMovesAccumulate() {
        // Scaled down — a big view onto a small host — a slow drag moves
        // less than a pixel per callback. Discarding those outright means
        // the pointer never moves at all.
        var pad = Trackpad(scale: Trackpad.Scale(x: 0.25, y: 0.25))
        _ = pad.began(at(0, 0))
        #expect(pad.moved(at(1, 0)).isEmpty)
        #expect(pad.moved(at(2, 0)).isEmpty)
        #expect(pad.moved(at(4, 0)) == [.move(dx: 1, dy: 0)])
    }

    // ------------------------------------------------------------- states

    @Test("A session starts by connecting and says what it is waiting on")
    func startsConnecting() {
        var progress = StreamProgress()
        #expect(progress.state == .connecting(stage: nil))
        progress.stage("RTSP handshake")
        #expect(progress.state == .connecting(stage: "RTSP handshake"))
    }

    @Test("A picture arriving is what makes it a stream")
    func videoMakesItStreaming() {
        var progress = StreamProgress()
        progress.sawVideo()
        #expect(progress.state == .streaming)
        // The library keeps naming stages afterwards; a "Starting the
        // stream" label over a live desktop is worse than none.
        progress.stage("Control stream")
        #expect(progress.state == .streaming)
    }

    @Test("The first reason for a failure is the one kept")
    func theFirstReasonWins() {
        // What really happens: a stage fails with something diagnosable and
        // then the connection terminates with a generic code. Letting the
        // second win turns every explainable failure into "the stream
        // stopped".
        var progress = StreamProgress()
        progress.failed(StreamFailure.fromStageFailed("RTSP handshake", code: -1))
        progress.connectionTerminated(code: StreamFailure.unexpectedEarlyTermination)
        guard case .failed(let failure) = progress.state else {
            Issue.record("expected a failure")
            return
        }
        #expect(failure.reason.contains("rtsp handshake"))
    }

    @Test("A frame arriving after a failure does not hide it")
    func aLateFrameDoesNotOverwriteAnError() {
        // The decoder runs on its own thread, so this ordering is real.
        var progress = StreamProgress()
        progress.failed(StreamFailure(reason: "No video arrived."))
        progress.sawVideo()
        #expect(progress.isOver)
    }

    @Test("A host closing the session is not an error")
    func aGracefulEndIsNotAFailure() {
        var progress = StreamProgress()
        progress.sawVideo()
        progress.connectionTerminated(code: StreamFailure.gracefulTermination)
        #expect(progress.state == .ended(.hostEnded))
    }

    @Test("Disconnecting does not overwrite a reason somebody is reading")
    func disconnectDoesNotHideAFailure() {
        var progress = StreamProgress()
        progress.failed(StreamFailure(reason: "The stream stopped."))
        progress.ended(.disconnected)
        guard case .failed = progress.state else {
            Issue.record("expected the failure to survive")
            return
        }
    }

    @Test("Every failure a person can hit says what is wrong in words")
    func failuresAreInWords() {
        for code in [Int32(-100), -101, -102, -103, -104, -9999] {
            let failure = try! #require(StreamFailure.fromConnectionTerminated(code))
            #expect(!failure.reason.isEmpty)
            // No error code in front of someone: it names a failure they
            // cannot act on.
            #expect(!failure.reason.contains("\(code)"))
            #expect(failure.reason.hasSuffix("."))
        }
        #expect(StreamFailure.fromConnectionTerminated(0) == nil)
    }

    @Test("A host that has forgotten this device is not offered a retry")
    func forgottenDevicesAreNotOfferedARetry() {
        let failure = StreamFailure.from(DuskError.notPaired("It does not recognise this device."))
        #expect(!failure.worthRetrying)
        #expect(failure.needsPairing)
        // Everything else is worth one.
        #expect(StreamFailure.from(DuskError.failed("It went away.")).worthRetrying)
    }
}
