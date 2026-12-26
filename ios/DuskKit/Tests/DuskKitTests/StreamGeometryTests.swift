import Foundation
import Testing

@testable import DuskKit

/// The arithmetic behind a picture that fills the glass and has no green
/// border.
///
/// Both halves are here because both were found on hardware rather than
/// reasoned out: an AMD card on Linux sent its HEVC padding as green, and a
/// host that answers a size other than the one it was asked for stretched the
/// picture and put every pointer position out by the difference.
@Suite("Stream geometry")
struct StreamGeometryTests {

    // -------------------------------------------------- encoder alignment

    @Test("An aligned size needs 64 across and 16 down")
    func whatCountsAsAligned() {
        #expect(EncoderSize.isAligned(width: 1984, height: 1360))
        // The fallback, and the reason it is not offered HEVC: 1920 divides
        // by 64, 1080 does not divide by 16.
        #expect(!EncoderSize.isAligned(width: 1920, height: 1080))
        #expect(!EncoderSize.isAligned(width: 2034, height: 1398))
        #expect(EncoderSize.isAligned(width: 3840, height: 2160))
    }

    @Test("What an iPad really asked for comes back aligned and no bigger")
    func aRealTabletSize() {
        // Both of these are from a Linux host's log: an iPad in a resizable
        // window at 2x, which is where this was found.
        for wanted in [(UInt32(2034), UInt32(1398)), (2852, 2006)] {
            let got = EncoderSize.aligned(width: wanted.0, height: wanted.1)
            #expect(EncoderSize.isAligned(width: got.width, height: got.height))
            #expect(got.width <= wanted.0)
            #expect(got.height <= wanted.1)
            // Nearby, not a resolution step down.
            #expect(Double(got.width) >= Double(wanted.0) * 0.9)
            #expect(Double(got.height) >= Double(wanted.1) * 0.9)
            // And no more than a tenth of the area, which is what stops a
            // tiny gain in aspect ratio buying a visibly softer picture.
            #expect(
                Double(got.width) * Double(got.height)
                    >= Double(wanted.0) * Double(wanted.1) * 0.9)
            // And the shape survives it, which is the whole point of asking
            // for a size at all.
            let before = Double(wanted.0) / Double(wanted.1)
            let after = Double(got.width) / Double(got.height)
            #expect(abs(after - before) < 0.01)
        }
    }

    @Test("A tablet's own panel size loses a little, not a tenth of its width")
    func theAreaRuleHolds() {
        // Without the area rule this came back 2176x1520 — 9% narrower, to
        // save eight pixels of bar. Softer text is what someone sees; eight
        // pixels at an edge is not.
        #expect(EncoderSize.aligned(width: 2388, height: 1668) == (2368, 1648))
    }

    @Test("A size that is already aligned is left alone")
    func alignedSizesAreUntouched() {
        #expect(EncoderSize.aligned(width: 1920, height: 1088) == (1920, 1088))
        #expect(EncoderSize.aligned(width: 3840, height: 2160) == (3840, 2160))
    }

    @Test("Never larger, whatever the shape")
    func neverLarger() {
        // Every size an iPhone or iPad panel or window is likely to be,
        // plus the awkward ones either side of a multiple.
        for width in stride(from: UInt32(640), through: 3200, by: 7) {
            for height in [UInt32(360), 721, 1079, 1398, 1668, 2006] {
                let got = EncoderSize.aligned(width: width, height: height)
                #expect(got.width <= width)
                #expect(got.height <= height)
                #expect(EncoderSize.isAligned(width: got.width, height: got.height))
                #expect(got.width > 0 && got.height > 0)
            }
        }
    }

    @Test("A size below one aligned step comes back as it was")
    func tinySizesAreNotZeroed() {
        // There is no aligned size at or below these, and answering zero
        // would be worse than answering something an encoder pads.
        #expect(EncoderSize.aligned(width: 40, height: 1000) == (40, 1000))
        #expect(EncoderSize.aligned(width: 1000, height: 8) == (1000, 8))
        #expect(EncoderSize.aligned(width: 0, height: 0) == (0, 0))
    }

    // ------------------------------------------------------- codec choice

    @Test("An unaligned size from a host that named no OS is offered H.264 only")
    func unalignedMeansH264() {
        // The 1920x1080 fallback: nothing answered, so nothing says the
        // encoder is one that pads.
        let formats = StreamSettings.formats(forAnswered: (1920, 1080), hostOS: nil)
        #expect(formats == [.h264])
        #expect(!formats.contains(.hevc))
    }

    @Test("An aligned size gets both codecs whatever the host runs")
    func alignedMeansBoth() {
        #expect(StreamSettings.formats(forAnswered: (1984, 1360), hostOS: nil) == .duskDefault)
        #expect(StreamSettings.formats(forAnswered: (1984, 1360), hostOS: "linux") == .duskDefault)
    }

    @Test("Windows and macOS keep HEVC at any size")
    func theBugIsNotEverywhere() {
        #expect(StreamSettings.formats(forAnswered: (1920, 1080), hostOS: "windows") == .duskDefault)
        #expect(StreamSettings.formats(forAnswered: (1920, 1080), hostOS: "macOS") == .duskDefault)
        // And a host that runs something else does not.
        #expect(StreamSettings.formats(forAnswered: (1920, 1080), hostOS: "linux") == [.h264])
    }

    @Test("A picture H.264 cannot carry keeps HEVC")
    func bigPicturesKeepHevc() {
        // A 5K monitor answered to a client that asked for a tablet: H.264
        // is not a fallback for something it cannot decode.
        #expect(StreamSettings.formats(forAnswered: (5120, 2880), hostOS: "linux").contains(.hevc))
        #expect(StreamSettings.formats(forAnswered: (3440, 1440), hostOS: "linux") == [.h264])
    }

    // -------------------------------------------------------- the picture

    private func area(_ width: Double, _ height: Double) -> PictureRect {
        PictureRect(x: 0, y: 0, width: width, height: height)
    }

    @Test("A picture the shape of the area fills it")
    func anExactFit() {
        let rect = PictureRect.fitting((1920, 1080), in: area(960, 540))
        #expect(rect == PictureRect(x: 0, y: 0, width: 960, height: 540))
    }

    @Test("A picture wider than the area gets bars above and below, centred")
    func barsRatherThanStretching() {
        // The host answered with its own 21:9 monitor to a tablet asking for
        // 3:2, which is what a host with no virtual display does.
        let rect = PictureRect.fitting((3440, 1440), in: area(1000, 700))
        #expect(rect.width == 1000)
        #expect(abs(rect.height - 1000 * 1440 / 3440) < 0.001)
        #expect(rect.x == 0)
        // Centred: the same gap top and bottom.
        #expect(abs(rect.y - (700 - rect.height) / 2) < 0.001)
        // And never stretched, which is the thing that makes text unreadable.
        #expect(abs(rect.width / rect.height - 3440.0 / 1440.0) < 0.001)
    }

    @Test("A picture taller than the area gets bars at the sides")
    func tallPictures() {
        let rect = PictureRect.fitting((1000, 2000), in: area(800, 800))
        #expect(rect.height == 800)
        #expect(rect.width == 400)
        #expect(rect.x == 200)
        #expect(rect.y == 0)
    }

    @Test("The picture sits inside the area it is given, corners and all")
    func insideAnInsetArea() {
        // What fix 3 hands it: the view minus whatever the display's rounded
        // corners need.
        let rect = PictureRect.fitting(
            (1920, 1080), in: PictureRect(x: 59, y: 0, width: 1000, height: 600))
        #expect(rect.x >= 59)
        #expect(rect.x + rect.width <= 59 + 1000 + 0.001)
        #expect(rect.y >= 0)
        #expect(rect.y + rect.height <= 600 + 0.001)
    }

    @Test("A stream with no size yet leaves the area alone")
    func nothingToFit() {
        #expect(PictureRect.fitting((0, 0), in: area(100, 100)) == area(100, 100))
    }

    // --------------------------------------------------- pointer position

    @Test("A pointer over the middle of the picture is in the middle of the desktop")
    func theMiddleIsTheMiddle() {
        let rect = PictureRect(x: 100, y: 50, width: 800, height: 600)
        let got = rect.position(of: Trackpad.Point(x: 500, y: 350))
        #expect(got == .moveTo(x: 400, y: 300, referenceWidth: 800, referenceHeight: 600))
    }

    @Test("A pointer over a bar points at the edge of the desktop, not off it")
    func clampedToThePicture() {
        let rect = PictureRect(x: 100, y: 50, width: 800, height: 600)
        // Left of the picture entirely, which is where the pointer is when
        // the host answered a shape the glass is not.
        #expect(
            rect.position(of: Trackpad.Point(x: 0, y: 0))
                == .moveTo(x: 0, y: 0, referenceWidth: 800, referenceHeight: 600))
        #expect(
            rect.position(of: Trackpad.Point(x: 9999, y: 9999))
                == .moveTo(x: 800, y: 600, referenceWidth: 800, referenceHeight: 600))
    }

    @Test("The reference is the picture's own size, not the view's")
    func theReferenceIsThePicture() {
        // Which is what makes this independent of zoom and of the bars: the
        // library scales from the reference onto the host's real pixels.
        let rect = PictureRect(x: 0, y: 120, width: 1194, height: 594)
        guard case .moveTo(_, _, let refW, let refH)? = rect.position(of: Trackpad.Point(x: 1, y: 121))
        else {
            Issue.record("expected an absolute position")
            return
        }
        #expect(refW == 1194)
        #expect(refH == 594)
    }

    @Test("A picture with no size has nowhere to point")
    func noPictureNoPosition() {
        #expect(PictureRect(x: 0, y: 0, width: 0, height: 0).position(of: Trackpad.Point(x: 1, y: 1)) == nil)
    }
}
