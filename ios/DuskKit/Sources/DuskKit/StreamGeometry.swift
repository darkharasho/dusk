import Foundation

/// The sizes an encoder is happy with, and where a picture goes on the glass.
///
/// All of it is arithmetic over integers and doubles with no UIKit in it, for
/// the same reason ``Trackpad`` has none: the view can only be tried, and
/// these can be checked.

// ------------------------------------------------------- encoder alignment

/// A size an encoder will not pad.
///
/// # Why this exists
///
/// Measured against a Linux host with an AMD card: Mesa's HEVC encoder pads
/// the picture up to a multiple of 64 across and 16 down, and the padding is
/// *sent* — it arrives as a green band down the right edge and along the
/// bottom. H.264 on the same card is clean at any size. So the fix is to ask
/// for a size that needs no padding, and the fallback is to stop offering
/// HEVC to a host that answered with a size that does.
///
/// Both rules are the encoder's, not the protocol's, and no other host needs
/// them — which is why asking small is only ever a few pixels and never a
/// resolution step.
public enum EncoderSize {
    /// What the width has to divide by.
    public static let widthMultiple: UInt32 = 64
    /// What the height has to divide by.
    public static let heightMultiple: UInt32 = 16

    /// How much may be given up to get there: a tenth, of each edge *and*
    /// of the area.
    ///
    /// Both, because either on its own lets the aspect ratio buy something
    /// it should not. A tenth off each edge alone permits a fifth off the
    /// area — 2388x1668 comes back as 2176x1520, 9% narrower, to save eight
    /// pixels of bar, and 9% of width is text that is visibly softer where
    /// eight pixels at an edge is nothing anyone sees. With the area held to
    /// a tenth as well, the same ask comes back 2368x1648 and the worst real
    /// case is about nine pixels of bar.
    public static let mostToGiveUp: Double = 0.10

    /// Whether a size needs no padding.
    public static func isAligned(width: UInt32, height: UInt32) -> Bool {
        width % widthMultiple == 0 && height % heightMultiple == 0
    }

    /// The nearest aligned size that is no larger than the one asked for.
    ///
    /// Never larger, because the point is the shape of the *device*: a
    /// picture bigger than the glass is scaled down again and the text this
    /// is for stops being crisp. Among the candidates within
    /// ``mostToGiveUp``, the one whose aspect ratio is closest to what was
    /// wanted wins — bars at an edge are what somebody sees, and a few
    /// thousand pixels of area are not. Ties go to the larger picture.
    ///
    /// A size smaller than one aligned step in either axis comes back
    /// unchanged: there is no aligned size at or below it, and answering
    /// zero would be worse than answering something an encoder pads.
    public static func aligned(
        width: UInt32, height: UInt32
    ) -> (width: UInt32, height: UInt32) {
        guard width >= widthMultiple, height >= heightMultiple else { return (width, height) }

        let wanted = Double(width) / Double(height)
        let widths = candidates(width, step: widthMultiple)
        let heights = candidates(height, step: heightMultiple)

        let leastArea = Double(width) * Double(height) * (1 - mostToGiveUp)

        // The largest pair, which is also what stands if the area rule
        // excludes everything — a size so small that rounding both edges
        // down costs a tenth of it. Still aligned and still no larger.
        var best = (width: widths[0], height: heights[0])
        var bestError = Double.infinity
        for w in widths {
            for h in heights {
                guard Double(w) * Double(h) >= leastArea else { continue }
                let error = abs(Double(w) / Double(h) - wanted)
                let area = UInt64(w) * UInt64(h)
                let bestArea = UInt64(best.width) * UInt64(best.height)
                // A hair of tolerance on the comparison, so two candidates
                // that are the same ratio in all but floating-point noise
                // are decided by area rather than by rounding.
                if error < bestError - 1e-9 || (abs(error - bestError) <= 1e-9 && area > bestArea) {
                    best = (w, h)
                    bestError = error
                }
            }
        }
        return best
    }

    /// Every multiple of `step` from the largest that fits down to the
    /// smallest worth considering.
    private static func candidates(_ value: UInt32, step: UInt32) -> [UInt32] {
        let floor = UInt32(Double(value) * (1 - mostToGiveUp))
        var out: [UInt32] = []
        var candidate = (value / step) * step
        while candidate >= floor, candidate >= step {
            out.append(candidate)
            candidate -= step
        }
        // `value / step * step` is always in range, so this cannot be empty
        // for a value of at least one step — but a floor that lands exactly
        // on it would otherwise depend on the comparison above.
        return out.isEmpty ? [(value / step) * step] : out
    }
}

// --------------------------------------------------------- the picture rect

/// Where the picture sits inside the area it is given.
///
/// One value used by four things that have to agree — the layer's bounds, the
/// layer's position, the trackpad's scale and where an indirect pointer is
/// pointing. They used to each take the view's own size, which is right only
/// while the host streams exactly the shape it was asked for; the moment it
/// answers something else, the picture is stretched and every pointer
/// position is wrong by the difference.
public struct PictureRect: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var centreX: Double { x + width / 2 }
    public var centreY: Double { y + height / 2 }

    /// Fit `picture` inside `area`, centred, keeping its aspect ratio.
    ///
    /// Never stretched: a desktop squashed to the shape of a phone is
    /// unreadable in a way bars at an edge are not.
    public static func fitting(
        _ picture: (width: UInt32, height: UInt32),
        in area: PictureRect
    ) -> PictureRect {
        guard picture.width > 0, picture.height > 0, area.width > 0, area.height > 0 else {
            return area
        }
        // The limiting edge is taken from the area exactly rather than
        // through a scale factor. `area.width / picture.width * picture.width`
        // is 1000.0000000000001 for real numbers, and a picture a thousandth
        // of a pixel wider than the area it was fitted into is a picture
        // under the corner this is all about.
        let wanted = Double(picture.width) / Double(picture.height)
        let width: Double
        let height: Double
        if wanted >= area.width / area.height {
            width = area.width
            height = area.width / wanted
        } else {
            height = area.height
            width = area.height * wanted
        }
        return PictureRect(
            x: area.x + (area.width - width) / 2,
            y: area.y + (area.height - height) / 2,
            width: width, height: height)
    }

    /// Where a point on the glass is in the picture, as an absolute position.
    ///
    /// Clamped to the picture, so a pointer over a bar still points at the
    /// edge of the desktop rather than off it. The reference size handed to
    /// the host is the picture's own, which is what makes this independent of
    /// the view: the streaming library scales the position from the reference
    /// onto the host's real pixels itself.
    ///
    /// `nil` for a picture with no size, which is a stream that has not
    /// started.
    public func position(of point: Trackpad.Point) -> PointerInput? {
        guard width >= 1, height >= 1 else { return nil }
        let localX = min(max(point.x - x, 0), width)
        let localY = min(max(point.y - y, 0), height)
        return .moveTo(
            x: Int16(clamping: Int(localX.rounded())),
            y: Int16(clamping: Int(localY.rounded())),
            referenceWidth: Int16(clamping: Int(width.rounded())),
            referenceHeight: Int16(clamping: Int(height.rounded())))
    }
}
