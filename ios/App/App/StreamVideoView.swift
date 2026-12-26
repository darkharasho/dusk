// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import AVFoundation
import UIKit

/// The picture, and the glass over it.
///
/// Two jobs that cannot be separated: the decoder writes into a layer this
/// view owns, and every touch on that layer is pointer input for the machine
/// the picture came from. Splitting them would mean a transparent view over
/// the layer and a second coordinate space to keep in step.
///
/// What it is deliberately *not*: a direct pointer. A finger here moves the
/// pointer like a trackpad — see ``Trackpad`` for every reason why — so the
/// finger and the pointer are never in the same place, and this view never
/// draws a cursor of its own. The host draws its own.
final class StreamVideoView: UIView, DuskVideoSurface {
    /// Where pointer input goes. Set by the view controller, which owns the
    /// connection; nil before one exists, which is when the picture is not
    /// there to touch anyway.
    var input: StreamInput?

    /// The size the host is streaming at, so a finger's travel can be scaled
    /// to it. Set once the host has said.
    var hostSize: (width: UInt32, height: UInt32) = (0, 0) {
        didSet { resizeTrackpad() }
    }

    /// How much the picture is zoomed, and where. Local to this device: the
    /// host knows nothing about it, which is the point — pinching to read
    /// small text must not resize somebody's desktop.
    private(set) var zoom: CGFloat = 1

    private var pad = Trackpad()
    /// The timer behind "hold, then drag". ``Trackpad`` has no clock of its
    /// own on purpose; this is it.
    private var holdTimer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = DuskInk.ground
        isMultipleTouchEnabled = true
        // The picture is the whole point of the screen; nothing should be
        // able to put a selection or a menu over it.
        isUserInteractionEnabled = true

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        // Pinch and the trackpad coexist: `touchesMoved` sees two fingers
        // and scrolls, which is right until the fingers start separating.
        // The recognizer decides that and `pinched` suppresses the scroll
        // while it is doing so.
        pinch.delegate = self
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { nil }

    // ------------------------------------------------------------ the layer

    /// The decoder's layer is this view's own layer.
    ///
    /// Upstream adds an `AVSampleBufferDisplayLayer` as a sublayer and keeps
    /// it positioned by hand. Dusk keeps that arrangement — the vendored
    /// renderer does the adding — so this view is an ordinary one and the
    /// layer sits inside it.
    func duskVideoAreaSize() -> CGSize {
        // The whole view. The host has been asked to stream at this device's
        // shape, so there is nothing to letterbox; if it could not manage it,
        // filling the view is still the right answer for a desktop being
        // read, and `zoom` is how someone gets at a corner of it.
        bounds.size
    }

    /// Take the last session's picture away. Each renderer adds a layer of
    /// its own, so without this a reconnect stacks a new one on a dead one.
    func removePicture() {
        for sublayer in layer.sublayers ?? [] where sublayer is AVSampleBufferDisplayLayer {
            sublayer.removeFromSuperlayer()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The renderer sized its layer against the bounds it was made with.
        // After a rotation or a keyboard appearing, that is stale.
        for sublayer in layer.sublayers ?? [] where sublayer is AVSampleBufferDisplayLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sublayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            sublayer.bounds = CGRect(origin: .zero, size: duskVideoAreaSize())
            CATransaction.commit()
        }
        resizeTrackpad()
    }

    private func resizeTrackpad() {
        guard hostSize.width > 0, hostSize.height > 0, bounds.width > 0 else { return }
        pad.resize(
            to: Trackpad.Scale(
                viewSize: (width: Double(bounds.width), height: Double(bounds.height)),
                hostSize: hostSize))
    }

    // ------------------------------------------------------------- touches

    /// Every finger on the glass, in this view's coordinates.
    ///
    /// Taken from the event rather than from the `touches` set each callback
    /// hands over: that set is only the fingers that *changed*, and a
    /// two-finger scroll where one finger holds still would read as one
    /// finger moving.
    private func points(_ event: UIEvent?) -> [Trackpad.Point] {
        (event?.allTouches ?? [])
            .filter { $0.phase != .ended && $0.phase != .cancelled }
            .map {
                let p = $0.location(in: self)
                return Trackpad.Point(x: Double(p.x), y: Double(p.y))
            }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let all = points(event)
        send(pad.began(all))
        holdTimer?.invalidate()
        if all.count == 1 {
            holdTimer = Timer.scheduledTimer(withTimeInterval: Trackpad.holdToDrag, repeats: false) {
                [weak self] _ in
                guard let self else { return }
                send(pad.heldLongEnough())
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        send(pad.moved(points(event)))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        holdTimer?.invalidate()
        holdTimer = nil
        send(pad.ended(remaining: points(event)))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        holdTimer?.invalidate()
        holdTimer = nil
        send(pad.cancelled())
    }

    private func send(_ events: [PointerInput]) {
        guard !events.isEmpty else { return }
        input?.send(events)
    }

    /// Put anything held back up.
    ///
    /// Called before the view goes away. A session that ends with the left
    /// button down leaves the host's desktop mid-drag, which is exactly the
    /// "leave it as it was" this is not allowed to break.
    func releaseEverything() {
        holdTimer?.invalidate()
        holdTimer = nil
        send(pad.cancelled())
    }

    // ---------------------------------------------------------------- zoom

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            // Between 1x and 4x. Below 1 the picture would float in the
            // middle of a black screen, which is not a thing to offer on a
            // stream that was asked for at the panel's own size.
            zoom = min(max(zoom * recognizer.scale, 1), 4)
            recognizer.scale = 1
            apply(zoom: zoom)
        case .ended, .cancelled, .failed:
            // Snapping back to exactly 1 matters: a zoom of 1.02 leaves the
            // picture a pixel off and soft for the rest of the session.
            if zoom < 1.05 {
                zoom = 1
                UIView.animate(withDuration: 0.2) { self.apply(zoom: 1) }
            }
        default:
            break
        }
    }

    private func apply(zoom: CGFloat) {
        transform = CGAffineTransform(scaleX: zoom, y: zoom)
    }
}

extension StreamVideoView: UIGestureRecognizerDelegate {
    /// The pinch runs alongside the raw touch handling rather than instead
    /// of it. Without this, UIKit cancels the touches the trackpad is
    /// tracking the moment the pinch is recognised, and a two-finger scroll
    /// that drifts apart slightly leaves the pointer stuck.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}