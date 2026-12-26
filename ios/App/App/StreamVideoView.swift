// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import AVFoundation
import UIKit

/// Whether the picture fills the whole view or keeps clear of the display's
/// rounded corners.
///
/// Remembered, because it is a preference about a screen rather than about a
/// machine: somebody who would rather have the corners cut off than lose a
/// strip of desktop wants that every time, on this device.
enum StreamFill {
    private static let key = "dusk.stream.fillScreen"

    /// Off by default. A desktop's own corners — the start button, the clock
    /// — are the first thing a rounded display eats, and losing them is a
    /// worse first impression than a slightly smaller picture.
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// The picture, and the glass over it.
///
/// Two jobs that cannot be separated: the decoder writes into a layer this
/// view owns, and every touch on that layer is pointer input for the machine
/// the picture came from. Splitting them would mean a transparent view over
/// the layer and a second coordinate space to keep in step.
///
/// What it is deliberately *not*: a direct pointer for a *finger*. A finger
/// here moves the pointer like a trackpad — see ``Trackpad`` for every reason
/// why — so the finger and the pointer are never in the same place, and this
/// view never draws a cursor of its own. The host draws its own. An iPad's
/// trackpad or mouse is the opposite case and is handled below: it has a
/// position on the glass, and the desktop's pointer has to be at the same
/// place.
///
/// # One rectangle, four users
///
/// ``picture`` is where the decoded frame actually is, and everything that
/// has to agree about it reads that one value: the display layer's bounds and
/// position, the trackpad's scale, and where an indirect pointer is pointing.
/// They each used to take the view's own size, which is right only while the
/// host streams exactly the shape it was asked for — and the moment it
/// answers something else, the picture is stretched and every pointer
/// position is out by the difference.
final class StreamVideoView: UIView, DuskVideoSurface {
    /// Where pointer input goes. Set by the view controller, which owns the
    /// connection; nil before one exists, which is when the picture is not
    /// there to touch anyway.
    var input: StreamInput?

    /// The size the host is streaming at, so the picture can be placed and a
    /// finger's travel scaled to it. Set once the host has said.
    var hostSize: (width: UInt32, height: UInt32) = (0, 0) {
        didSet { refit() }
    }

    /// Whether the picture takes the whole view, corners and all.
    var fillsScreen: Bool = StreamFill.isOn {
        didSet {
            guard oldValue != fillsScreen else { return }
            StreamFill.isOn = fillsScreen
            refit()
        }
    }

    /// Where the decoded picture is, in this view's own coordinates.
    private(set) var picture: CGRect = .zero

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

    // ------------------------------------------------------------ the area

    /// What the picture may use: the whole view, or the part of it that is
    /// clear of the display's — or the window's — rounded corners.
    ///
    /// Asked for by the view controller too, because the size the host is
    /// asked for has to be this shape. A host asked for the view's shape and
    /// shown in this one would have bars at two edges on top of the corners.
    var contentRect: CGRect {
        fillsScreen ? bounds : bounds.inset(by: clearance)
    }

    /// What has to be left clear around the picture.
    ///
    /// Two sources, because the corner that eats the picture is not the same
    /// thing on the two devices. A phone in landscape has the display's own
    /// corners and its island, which is what the safe area is for. An iPad on
    /// iPadOS 26 is in a resizable window with corners of its *own*, and the
    /// safe area alone says nothing about those — `UIViewLayoutRegion`'s
    /// corner adaptation is the API that does, and it is asked on the
    /// horizontal axis because a desktop is wider than it is tall and
    /// narrowing it costs less picture than shortening it would.
    ///
    /// The bottom is given back: what sits there is the home indicator, over
    /// the taskbar on most desktops, and the taskbar is still perfectly
    /// readable under it. Anything the corner adaptation adds *beyond* the
    /// indicator is kept. The top is not given back — on an iPadOS window
    /// that is where the system's own window controls are, and a close
    /// button over somebody's desktop is worse than a strip of black.
    private var clearance: UIEdgeInsets {
        var insets: UIEdgeInsets
        if #available(iOS 26.0, *) {
            insets = edgeInsets(for: .safeArea(cornerAdaptation: .horizontal))
        } else {
            insets = safeAreaInsets
        }
        insets.bottom = max(0, insets.bottom - safeAreaInsets.bottom)
        return insets
    }

    // ------------------------------------------------------------ the layer

    /// The decoder's layer is a sublayer of this view's.
    ///
    /// Upstream adds an `AVSampleBufferDisplayLayer` as a sublayer and keeps
    /// it positioned by hand. Dusk keeps that arrangement — the vendored
    /// renderer does the adding — so this view is an ordinary one and the
    /// layer sits inside it.
    func duskVideoAreaSize() -> CGSize {
        picture.isEmpty ? bounds.size : picture.size
    }

    /// Where the middle of the picture is.
    ///
    /// The renderer needs this as well as the size because the picture is
    /// aspect-fitted into the area rather than filling it: its centre is the
    /// view's only when the two happen to be the same shape.
    func duskVideoAreaCentre() -> CGPoint {
        picture.isEmpty
            ? CGPoint(x: bounds.midX, y: bounds.midY)
            : CGPoint(x: picture.midX, y: picture.midY)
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
        // After a rotation, a window being resized, or the keyboard
        // appearing, the rect the renderer sized its layer against is stale.
        // Nothing here ends the session: a window dragged to a new size
        // keeps the stream it had and the picture is refitted into it.
        refit()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        refit()
    }

    /// Work out where the picture goes, and put everything that depends on
    /// it in step.
    private func refit() {
        let area = contentRect
        guard area.width > 0, area.height > 0 else { return }
        let fitted = PictureRect.fitting(
            hostSize,
            in: PictureRect(
                x: Double(area.minX), y: Double(area.minY),
                width: Double(area.width), height: Double(area.height)))
        picture = CGRect(
            x: fitted.x, y: fitted.y, width: fitted.width, height: fitted.height)

        // No animation: a picture that slides into place after every layout
        // pass reads as a stutter in the stream.
        for sublayer in layer.sublayers ?? [] where sublayer is AVSampleBufferDisplayLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sublayer.position = duskVideoAreaCentre()
            sublayer.bounds = CGRect(origin: .zero, size: duskVideoAreaSize())
            CATransaction.commit()
        }
        #if DEBUG
            previewPicture?.frame = picture
        #endif
        resizeTrackpad()
    }

    private func resizeTrackpad() {
        guard hostSize.width > 0, hostSize.height > 0, picture.width > 0, picture.height > 0
        else { return }
        // Against the picture rather than the view: a finger should travel
        // the same distance on the glass as the pointer does on the picture
        // under it, and on a view with bars those are not the same rectangle.
        pad.resize(
            to: Trackpad.Scale(
                viewSize: (width: Double(picture.width), height: Double(picture.height)),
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
        #if DEBUG
            for event in events { recorder?(event) }
        #endif
        input?.send(events)
    }

    #if DEBUG
        /// A stand-in for the decoder's layer, for ``StreamPreview``.
        ///
        /// Follows ``picture`` exactly as that layer does, so a screenshot of
        /// the preview is evidence about where a real frame would go — and
        /// about Fit and Fill, which move nothing else.
        var previewPicture: UIView? {
            didSet {
                oldValue?.removeFromSuperview()
                if let previewPicture {
                    addSubview(previewPicture)
                    previewPicture.frame = picture
                }
            }
        }

        /// Everything this view turns a touch into, for ``StreamPreview``.
        ///
        /// The only way to see that a finger reaches the input path at all
        /// without a host on the other end: the events are produced here
        /// whether or not a session is live, so a recorder proves the
        /// hit-testing, the gesture recognizers and the presentation are not
        /// swallowing them. Compiled out of a release.
        var recorder: ((PointerInput) -> Void)?
    #endif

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
