import Foundation

/// What a touch becomes, on the way to a desktop.
///
/// A desktop being read is not a game, and this is the type where that stops
/// being a slogan: a game wants the finger to *be* the pointer, and a
/// desktop wants the finger to be a trackpad under it. Every rule below
/// follows from that.
///
/// Modelled on moonlight-ios's `RelativeTouchHandler`, which had already
/// reached the same conclusions — the 5-pixel slop, the 650 ms hold before a
/// drag, the right-click on two fingers lifting together. What is different
/// is that this is a value type with no UIKit in it, so the mapping can be
/// tested rather than only tried.
public enum PointerInput: Sendable, Equatable {
    /// Move the pointer by this much, in the host's own pixels.
    case move(dx: Int16, dy: Int16)
    /// Put the pointer *there*, in a reference space of this size.
    ///
    /// What an indirect pointer — an iPad's trackpad or mouse — produces,
    /// and the one case a finger never does. A finger is a trackpad under
    /// the pointer and has no position to speak of; a pointer has a position
    /// on the glass and the desktop's own pointer has to be at the same
    /// place, or hovering over a menu highlights the wrong item.
    case moveTo(x: Int16, y: Int16, referenceWidth: Int16, referenceHeight: Int16)
    /// Scroll by this much. Positive is content moving up — the same
    /// direction a trackpad's two fingers moving up scrolls a page.
    case scroll(amount: Int16)
    /// Scroll sideways by this much, which only a trackpad or a wheel with a
    /// second axis can ask for.
    case scrollHorizontally(amount: Int16)
    case press(Button)
    case release(Button)
    /// Press and release, for a tap. One value rather than two so the pair
    /// cannot be separated by whatever happens between them, and so the
    /// short wait a host needs between them lives in one place.
    case click(Button)

    public enum Button: Sendable, Equatable {
        case left, right, middle
    }
}

/// Fingers on the glass, turned into pointer input.
///
/// A state machine rather than a pile of gesture recognizers: the rules
/// interact — a tap is "a touch that ended without moving and without
/// becoming a drag", which cannot be decided by any one recognizer — and
/// UIKit's recognizers would each have to be told about the others.
///
/// Not thread-safe and not meant to be: touches arrive on the main thread
/// and nothing else should be feeding it.
public struct Trackpad: Sendable {
    /// How far a finger may wander and still have been a tap.
    ///
    /// Five points, which is moonlight-ios's number and is about a
    /// millimetre. Smaller and a tap on the move registers as a drag of
    /// nothing; larger and a short swipe reads as a click.
    public static let slop: Double = 5

    /// How long one finger must stay still before it becomes a drag.
    ///
    /// 650 ms, moonlight-ios's again. This is the "tap-then-drag" of the
    /// brief — hold, then move, and the button is down for the whole of it.
    public static let holdToDrag: TimeInterval = 0.650

    /// How much a finger's travel is multiplied by, for a host of a given
    /// size against a view of a given size.
    ///
    /// A pointer that moved one host pixel per screen point would crawl on a
    /// 4K host and race on a 1280×720 one. Upstream normalises to a fixed
    /// 1280×720 reference; Dusk scales to the host's real size instead,
    /// because for remote desktop the host is usually the same shape as the
    /// screen and a finger should then travel the same distance on both.
    public struct Scale: Sendable, Equatable {
        public let x: Double
        public let y: Double

        public init(viewSize: (width: Double, height: Double), hostSize: (width: UInt32, height: UInt32)) {
            x = viewSize.width > 0 ? Double(hostSize.width) / viewSize.width : 1
            y = viewSize.height > 0 ? Double(hostSize.height) / viewSize.height : 1
        }

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public struct Point: Sendable, Equatable {
        public let x: Double
        public let y: Double
        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    private var scale: Scale
    /// Where the fingers were last seen — one finger's position, or two
    /// fingers' midpoint.
    private var last: Point?
    /// Where this gesture started, for the slop test.
    private var origin: Point?
    /// Whether this gesture has travelled far enough to not be a tap.
    private var moved = false
    /// Whether the left button is held for a drag.
    private var dragging = false
    /// The most fingers this gesture ever had, which is what decides what a
    /// lift means. Counted at its peak rather than at the end because two
    /// fingers rarely leave at the same instant, and a right-click that
    /// became a left-click because one finger lifted a frame early is the
    /// bug this field exists for.
    private var peakTouches = 0

    public init(scale: Scale = Scale(x: 1, y: 1)) {
        self.scale = scale
    }

    /// Tell it the view or the host changed size.
    public mutating func resize(to scale: Scale) {
        self.scale = scale
    }

    /// Fingers went down. `points` is every finger currently on the glass.
    public mutating func began(_ points: [Point]) -> [PointerInput] {
        peakTouches = max(peakTouches, points.count)
        moved = false
        last = Self.centre(points)
        origin = last
        return []
    }

    /// Fingers moved.
    ///
    /// One finger moves the pointer. Two scroll — and *only* scroll, because
    /// a two-finger gesture that also moved the pointer would scroll the
    /// thing under wherever the pointer drifted to.
    public mutating func moved(_ points: [Point]) -> [PointerInput] {
        peakTouches = max(peakTouches, points.count)
        guard let centre = Self.centre(points), let previous = last else { return [] }

        if let origin, Self.distance(centre, origin) >= Self.slop {
            moved = true
        }

        switch points.count {
        case 1:
            let dx = Int16(clamping: Int((centre.x - previous.x) * scale.x))
            let dy = Int16(clamping: Int((centre.y - previous.y) * scale.y))
            guard dx != 0 || dy != 0 else {
                // Nothing whole to send. `last` deliberately does *not*
                // advance: scaled down — a big view onto a small host — a
                // slow drag moves less than a pixel per callback, and
                // discarding each of those means the pointer never moves at
                // all. Keeping the old anchor lets them add up.
                return []
            }
            last = centre
            return [.move(dx: dx, dy: dy)]
        case 2...:
            // Ten units per point, as upstream. The host's own scroll step
            // is a notch; this is the high-resolution event, so the
            // multiplier is what makes a short swipe move a page rather than
            // a line.
            let amount = Int16(clamping: Int((centre.y - previous.y) * 10))
            guard amount != 0 else { return [] }
            last = centre
            return [.scroll(amount: amount)]
        default:
            last = centre
            return []
        }
    }

    /// A finger was held still long enough to mean a drag.
    ///
    /// Called by whoever owns the clock — a timer set in `began` — rather
    /// than by this type, which has none. It takes effect only if nothing
    /// has moved since, because a hold that turned into a swipe was a swipe.
    public mutating func heldLongEnough() -> [PointerInput] {
        guard !moved, !dragging, peakTouches == 1 else { return [] }
        dragging = true
        return [.press(.left)]
    }

    /// Fingers lifted. `remaining` is what is still on the glass.
    ///
    /// Where a tap becomes a click: a gesture that never travelled and never
    /// became a drag was somebody tapping, and how many fingers it had at
    /// its peak says which button they meant.
    public mutating func ended(remaining: [Point]) -> [PointerInput] {
        var events: [PointerInput] = []

        if dragging {
            dragging = false
            events.append(.release(.left))
        } else if !moved {
            switch peakTouches {
            case 1: events.append(.click(.left))
            case 2: events.append(.click(.right))
            // Three fingers is a middle click, which is paste on X11 and
            // close-tab in every browser. Worth having and not worth a
            // setting.
            case 3: events.append(.click(.middle))
            default: break
            }
        }

        if remaining.isEmpty {
            last = nil
            origin = nil
            moved = false
            peakTouches = 0
        } else {
            // Going from two fingers to one: resynchronise on the finger
            // that is left, or the pointer jumps by the distance between
            // them on the next move. And mark it moved, so lifting that one
            // later is not read as a tap.
            last = Self.centre(remaining)
            origin = last
            moved = true
        }
        return events
    }

    /// The system took the touches away — a notification, a call.
    public mutating func cancelled() -> [PointerInput] {
        let events: [PointerInput] = dragging ? [.release(.left)] : []
        dragging = false
        moved = false
        peakTouches = 0
        last = nil
        origin = nil
        return events
    }

    /// Whether a button is currently held, so a view can decide whether it
    /// may be dismissed without leaving one down on the host.
    public var isDragging: Bool { dragging }

    private static func centre(_ points: [Point]) -> Point? {
        guard !points.isEmpty else { return nil }
        let sum = points.reduce((x: 0.0, y: 0.0)) { ($0.x + $1.x, $0.y + $1.y) }
        return Point(x: sum.x / Double(points.count), y: sum.y / Double(points.count))
    }

    private static func distance(_ a: Point, _ b: Point) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }
}
