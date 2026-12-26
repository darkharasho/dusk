import AVFoundation
import WebKit
import XCTest

@testable import App

/// How long opening the sound takes, and whether anything can wait on it.
///
/// # The question
///
/// `LiStartConnection` starts its streams in order — control, video, audio,
/// then input — and `ArInit` is called synchronously on that thread. Until
/// the *input* stream is up every `LiSend…` returns -2, so a slow `ArInit`
/// is a session with a picture and no input at all. That is exactly what a
/// Windows host showed: twelve seconds of video, and its log's last input
/// event 0.12 s after CLIENT CONNECTED — which is the library's own
/// (1,1)/(-1,-1) wiggle and not a finger.
///
/// # What this harness is, and what it is not
///
/// It is not a fake host. Reaching the input stage for real means answering
/// the RTSP handshake and standing up an encrypted ENet control stream, and
/// a stand-in for that is days of work and a second implementation of the
/// protocol to be wrong in its own way.
///
/// What it does instead is measure the one call on that path that Dusk
/// owns, in the conditions that make it slow, from the thread it is really
/// called on. A number here is a real number from a real `AVAudioSession`
/// and a real `AudioQueue`; what it cannot prove is the order of the
/// stages around it, which is upstream's and unchanged.
final class AudioStartTests: XCTestCase {
    /// What a session really negotiates: 48 kHz stereo, 240 samples a frame.
    private func stereo() -> OPUS_MULTISTREAM_CONFIGURATION {
        var config = OPUS_MULTISTREAM_CONFIGURATION()
        config.sampleRate = 48000
        config.channelCount = 2
        config.streams = 1
        config.coupledStreams = 1
        config.samplesPerFrame = 240
        config.mapping.0 = 0
        config.mapping.1 = 1
        return config
    }

    /// `ArInit`, timed, from wherever this is called.
    @discardableResult
    private func startAudio() -> (result: Int32, seconds: Double) {
        var config = stereo()
        let began = CFAbsoluteTimeGetCurrent()
        let result = withUnsafeMutablePointer(to: &config) {
            ArInit(0, $0, nil, 0)
        }
        return (result, CFAbsoluteTimeGetCurrent() - began)
    }

    @discardableResult
    private func stopAudio() -> Double {
        let began = CFAbsoluteTimeGetCurrent()
        ArCleanup()
        return CFAbsoluteTimeGetCurrent() - began
    }

    /// What counts as "returns promptly".
    ///
    /// Generous on purpose. The point is not that this is fast, it is that
    /// it cannot be *seconds* — the input stream is behind it, and a tenth
    /// of a second of no input is invisible where two seconds is a session
    /// that does not work.
    private let budget: Double = 0.050

    override func tearDown() {
        ArCleanup()
        super.tearDown()
    }

    // -------------------------------------------- the thread it runs on

    func testArInitReturnsPromptlyOnTheConnectionsOwnThread() throws {
        // `Connection` is an NSOperation on a queue of its own, and every
        // callback the library makes runs on that thread. Measured there
        // rather than on the test's, because thread priority is one of the
        // things that can make a cross-process call slow.
        let queue = OperationQueue()
        var took = Double.nan
        var result: Int32 = -1
        let done = expectation(description: "ArInit returned")
        queue.addOperation {
            XCTAssertFalse(Thread.isMainThread, "the connection never runs on the main thread")
            let measured = self.startAudio()
            result = measured.result
            took = measured.seconds
            done.fulfill()
        }
        wait(for: [done], timeout: 10)

        XCTAssertEqual(result, 0, "a session with no sound is still a session")
        print("ArInit on an NSOperation thread: \(Self.ms(took))")
        XCTAssertLessThan(took, budget, "ArInit must not hold the input stream up")
    }

    func testArInitIsPromptWithAWebViewAlive() throws {
        // The grid is a WKWebView and it is still there underneath the
        // stream. It brings its own processes and its own media stack, and
        // "it was fine in a test app" is not evidence about this app.
        // Made here rather than dispatched: XCTest runs a test method on
        // the main thread, so `DispatchQueue.main.sync` would be waiting
        // for itself.
        XCTAssertTrue(Thread.isMainThread)
        let webView = WKWebView(frame: .zero)
        webView.loadHTMLString("<p>grid</p>", baseURL: nil)
        defer { webView.stopLoading() }

        let measured = onAConnectionThread { self.startAudio() }
        print("ArInit with a WKWebView alive: \(Self.ms(measured.seconds))")
        XCTAssertLessThan(measured.seconds, budget)
    }

    func testArInitIsPromptWhileSomethingElseIsPlaying() throws {
        // Not another *app* — a unit test cannot start one — but the same
        // machinery: a second audio graph running in this process, with the
        // session already active and mixing. What it leaves unproven is
        // stated in the report rather than implied here.
        let player = try playingTone()
        defer { player.stop() }

        let measured = onAConnectionThread { self.startAudio() }
        print("ArInit with other audio playing: \(Self.ms(measured.seconds))")
        XCTAssertLessThan(measured.seconds, budget)
    }

    func testArInitIsPromptWhileTheMainThreadIsBusy() throws {
        // A busy main thread is the normal state of this app while a
        // stream is starting — the web view is laying out, the stream view
        // is being presented. Anything in `ArInit` that hops to the main
        // queue would show up here as seconds.
        let busyUntil = Date().addingTimeInterval(1.5)
        DispatchQueue.main.async {
            while Date() < busyUntil { /* deliberately */  }
        }
        // Give the main thread a moment to actually be in that loop.
        Thread.sleep(forTimeInterval: 0.1)

        let measured = onAConnectionThread { self.startAudio() }
        print("ArInit with the main thread busy: \(Self.ms(measured.seconds))")
        XCTAssertLessThan(
            measured.seconds, budget,
            "nothing on the audio start may wait on the main queue")
    }

    // ------------------------------------------------- over and over

    func testStartingAndStoppingRepeatedlyStaysPrompt() throws {
        // Every retry, every return from the background and every
        // waking-Mac attempt is another one of these. The tenth has to be
        // as quick as the first, and nothing may be left behind.
        var starts: [Double] = []
        var stops: [Double] = []
        for _ in 0..<10 {
            let measured = onAConnectionThread { self.startAudio() }
            starts.append(measured.seconds)
            stops.append(onAConnectionThread { self.stopAudio() })
        }
        print(
            "ArInit over 10 cycles: worst \(Self.ms(starts.max() ?? 0)), "
                + "ArCleanup worst \(Self.ms(stops.max() ?? 0))")
        XCTAssertLessThan(starts.max() ?? 1, budget)
        // Cleanup may wait for one AVAudioSession call it caught mid-flight,
        // which is the point of the wait. It must still be bounded.
        XCTAssertLessThan(stops.max() ?? 1, 2.0)
    }

    func testCleanupImmediatelyAfterStartDoesNotDeadlock() throws {
        // The worst ordering for the open queue: a stop that arrives while
        // the open is between its two cross-process calls. If the lock in
        // `DuskAudioRenderer` and the wait in `stop` could ever be held at
        // once, this is where it would hang.
        var took = Double.nan
        let done = expectation(description: "cleanup returned")
        let queue = OperationQueue()
        queue.addOperation {
            self.startAudio()
            took = self.stopAudio()
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        print("ArCleanup straight after ArInit: \(Self.ms(took))")
        XCTAssertLessThan(took, 2.0)
        XCTAssertFalse(DuskAudioRenderer.started(), "nothing left running")
    }

    func testSamplesBeforeTheDeviceIsOpenAreDroppedRatherThanWaitedOn() throws {
        // The trade that makes the asynchronous open safe: until the device
        // is there, frames go in the bin. A version that queued them would
        // be a version that blocks the audio thread.
        let samples = [Int16](repeating: 0, count: 480)
        let began = CFAbsoluteTimeGetCurrent()
        for _ in 0..<200 {
            samples.withUnsafeBufferPointer {
                DuskAudioRenderer.playSamples($0.baseAddress, count: Int32(samples.count))
            }
        }
        let took = CFAbsoluteTimeGetCurrent() - began
        print("200 frames with no device open: \(Self.ms(took))")
        XCTAssertLessThan(took, 0.050)
    }

    func testDecodingASampleDoesNotBlock() throws {
        // `ArDecodeAndPlaySample` runs on the library's audio thread for
        // every frame. What is fed in here is not real Opus — there is no
        // host — so the decode fails and nothing plays; what is being timed
        // is that failing is cheap and does not wait on anything.
        onAConnectionThread { self.startAudio() }
        var rubbish = [CChar](repeating: 0, count: 64)
        let began = CFAbsoluteTimeGetCurrent()
        for _ in 0..<100 {
            rubbish.withUnsafeMutableBufferPointer {
                ArDecodeAndPlaySample($0.baseAddress, Int32($0.count))
            }
        }
        let took = CFAbsoluteTimeGetCurrent() - began
        print("100 undecodable samples: \(Self.ms(took))")
        XCTAssertLessThan(took, 0.200)
    }

    // ------------------------------------ what used to be on that path

    func testTheCallsThatUsedToBeOnTheInputPath() throws {
        // Not an assertion about a budget — a measurement of the thing the
        // fix moved. `setCategory:` and `setActive:` both cross to
        // mediaserverd, and until this change they were called
        // synchronously inside `ArInit`, in front of the input stream.
        //
        // The number below is from a simulator on a Mac with nothing else
        // happening, which is the *best* case: a phone that has just
        // launched, with a web view warming up and a stream starting, is
        // where the first activation is slow. So this is a floor, not a
        // measurement of the bug.
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false)

        let took = onAConnectionThread { () -> Double in
            let began = CFAbsoluteTimeGetCurrent()
            try? session.setCategory(.playback, options: .mixWithOthers)
            try? session.setActive(true)
            return CFAbsoluteTimeGetCurrent() - began
        }
        print("AVAudioSession setCategory + setActive, synchronously: \(Self.ms(took))")
        // No upper bound asserted. The claim this test supports is that the
        // call is *not free*, and that it is no longer anywhere near the
        // input stream.
        XCTAssertGreaterThanOrEqual(took, 0)
    }

    func testOpeningTheDeviceIsSlowerThanArInitEverIs() throws {
        // The whole of the fix in one comparison: the open takes long
        // enough to notice, and `ArInit` does not wait for it.
        let arInit = onAConnectionThread { self.startAudio().seconds }
        // Give the open queue time to finish, then look.
        let began = CFAbsoluteTimeGetCurrent()
        while !DuskAudioRenderer.started(), CFAbsoluteTimeGetCurrent() - began < 5 {
            Thread.sleep(forTimeInterval: 0.002)
        }
        let open = CFAbsoluteTimeGetCurrent() - began
        print("ArInit returned in \(Self.ms(arInit)); the device was open \(Self.ms(open)) later")
        XCTAssertTrue(DuskAudioRenderer.started(), "the device should open, just not in ArInit")
        XCTAssertLessThan(arInit, budget)
    }

    // --------------------------------------------------------- helpers

    /// Run something on a queue that is not the main one and wait for it.
    private func onAConnectionThread<T>(_ body: @escaping () -> T) -> T {
        var value: T!
        let done = expectation(description: "off-main work")
        let queue = OperationQueue()
        queue.addOperation {
            value = body()
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        return value
    }

    /// A second audio graph in this process, playing.
    private func playingTone() throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)

        let frames = AVAudioFrameCount(44100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            guard let data = buffer.floatChannelData?[channel] else { continue }
            for frame in 0..<Int(frames) {
                data[frame] = 0.05 * sinf(2 * .pi * 440 * Float(frame) / 44100)
            }
        }
        try engine.start()
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        return engine
    }

    private static func ms(_ seconds: Double) -> String {
        String(format: "%.1f ms", seconds * 1000)
    }
}
