// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import AVFoundation
import UIKit

/// The machine a stream is for, as the grid knows it.
struct StreamMachine {
    let address: String
    let name: String
    /// What the grid measured. Decides whether this looks like a LAN or
    /// something further away, which is what caps the bitrate.
    let rttMs: UInt32
    /// The certificate this host presented when it paired, from
    /// ``PairedHosts``. Without it nothing is pinned.
    let serverCertPem: String?
}

/// A machine's desktop, full screen.
///
/// Presented over the web view rather than drawn in it: the picture is a
/// decoder writing into a `CALayer`, and every millisecond between a finger
/// and the pointer it moves is a millisecond a compositor would have added.
///
/// # What "full screen" has to cover
///
/// The brand strip as well as the page. `MastheadView` is UIKit rather than
/// HTML — see its own notes for why — and it is covered here only because
/// it is a *subview of the web view*, which is `MainViewController`'s own
/// view, which a `.fullScreen` presentation replaces. If it ever moves to
/// the window, this has to hide it explicitly. Checked on a simulator: no
/// strip over the picture on either a phone or a tablet.
///
/// # The four things it has to get right
///
/// - **Say what it is doing.** A launch can take seconds while a host
///   switches display mode, and a black screen with nothing on it reads as
///   broken.
/// - **Say why when it fails, in words.** Never a code: a number names a
///   failure nobody can act on.
/// - **Leave the host as it was.** Anything held goes up before this view
///   does, and the session is cancelled so the host closes it rather than
///   waiting for a timeout.
/// - **Survive the app going away.** iOS suspends a backgrounded app, which
///   kills the stream; coming back rejoins the session the host is still
///   running rather than starting a new one over the top of it.
final class StreamViewController: UIViewController {
    private let machine: StreamMachine
    private let dusk: Dusk
    private let identity: Identity

    private var progress = StreamProgress()
    private var session: StreamSession?
    private var settings: StreamSettings?
    private var connection: Connection?
    /// The queue the connection runs on, held because it has to outlive the
    /// call that starts it: `Connection` is an `NSOperation` that blocks for
    /// the length of the session, and a queue released out from under it
    /// takes the session with it.
    private var connectionQueue: OperationQueue?
    private var renderer: VideoDecoderRenderer?
    private var callbacks: StreamCallbacks?
    private let input = StreamInput()

    private let video = StreamVideoView()
    private let controls = StreamControls()
    private let keyboardField = StreamKeyboardField()
    private let status = StreamStatusView()

    /// Whether the first connection has been started. See `viewDidAppear`.
    private var hasConnected = false
    /// Which connection is current. Everything slow — the launch, and the
    /// library's callbacks — checks it before touching the screen, so an
    /// answer to an attempt that was closed or replaced is dropped.
    private var attempt = 0
    /// Whether this screen has been closed.
    private var hasLeft = false
    /// Whether there is a session on the host to close, and how long the
    /// app may be away before it is. See ``SessionGrace`` — and the Windows
    /// host that kept a session and left its monitor off.
    private var grace = SessionGrace()
    /// Told when this screen has gone, so the grid can start probing
    /// again. Set by ``DuskPlugin``, which suspended it.
    var onFinished: (() -> Void)?
    /// Told when something has to be said back on the grid. Set by
    /// ``DuskPlugin``, which is the only thing that can reach the page.
    var onNotice: ((String) -> Void)?
    /// Held while the app is away, so there is time to decide whether to
    /// close the session rather than being suspended mid-thought.
    private var awayTask: BackgroundTask?
    /// When the app went away, by the clock that does not move.
    private var wentAwayAt: TimeInterval = 0
    /// Whether the streaming client has finished stopping, and who is
    /// waiting to hear that it has.
    private var clientIsStopped = true
    private var whenClientStops: [() -> Void] = []
    /// Whether the app was put away while a stream was running, so coming
    /// back knows to reconnect rather than sit on a frozen frame.
    private var interrupted = false
    /// Which OS the host last said it runs, kept across the tries of one
    /// attempt: it is what decides whether a launch that went unanswered is
    /// worth waiting out. See ``HostWaking``.
    private var hostOS: String?
    /// The waiting-out of a machine that was asleep, for this attempt. Nil
    /// until something fails, and cleared by every fresh `connect()`.
    private var waking: HostWaking?
    /// When this attempt's first launch was asked for, by the clock that
    /// does not move when the system's does.
    private var attemptStartedAt: TimeInterval = 0
    /// Whether a frame has ever arrived in this screen's life. Decides
    /// whether leaving has to close a session nobody is using — see
    /// ``isAnAbandonedLaunch``.
    private var sawPicture = false
    /// Whether the streaming library said the connection started. Recorded
    /// because a session that produced a picture and no input at all left
    /// nothing on screen to tell the two halves apart — see
    /// ``StreamDetails``.
    private var connectionStarted = false
    /// The last stage the streaming library began, whether it finished, and
    /// when it began — the three facts that separate "the audio start is
    /// stuck" from "something after it is". See ``StreamDetails``.
    private var lastStage: String?
    private var lastStageFinished = false
    private var lastStageAt: TimeInterval = 0

    #if DEBUG
        /// Which of the stream's screens to show without a host. See
        /// ``StreamPreview``; nil in every build that is not a developer
        /// looking at a layout, and the whole thing is compiled out of a
        /// release.
        private var previewScreen: StreamPreview.Screen?
        /// How many pointer events the preview's recorder has seen, so the
        /// Details panel has a real number in it.
        fileprivate var previewInputCount = 0

        convenience init(
            machine: StreamMachine, dusk: Dusk, identity: Identity,
            preview: StreamPreview.Screen
        ) {
            self.init(machine: machine, dusk: dusk, identity: identity)
            previewScreen = preview
        }

        /// What the preview needs to reach, and nothing more.
        var videoForPreview: UIView { video }
        var controlsForPreview: StreamControls { controls }
        func showKeyboardForPreview() { keyboardField.becomeFirstResponder() }
    #endif

    init(machine: StreamMachine, dusk: Dusk, identity: Identity) {
        self.machine = machine
        self.dusk = dusk
        self.identity = identity
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        // No swipe-to-dismiss: a drag downwards is a scroll on a desktop,
        // and losing a session to one would be infuriating.
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { nil }

    // ------------------------------------------------------- the screen

    /// Landscape, because a desktop is wider than it is tall.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }
    /// The home indicator sits over the bottom of the picture — the taskbar,
    /// on most desktops.
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    /// A swipe from the bottom is a swipe on the desktop first; the system
    /// gesture needs a second one.
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.bottom] }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DuskInk.ground

        for subview in [video, keyboardField, status, controls] as [UIView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate(
            [video, controls, status].flatMap { subview in
                [
                    subview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    subview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    subview.topAnchor.constraint(equalTo: view.topAnchor),
                    subview.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                ]
            })
        // Zero-sized and invisible: it exists only to be first responder so
        // iOS shows a keyboard.
        NSLayoutConstraint.activate([
            keyboardField.widthAnchor.constraint(equalToConstant: 0),
            keyboardField.heightAnchor.constraint(equalToConstant: 0),
        ])

        video.input = input
        controls.delegate = self
        controls.fillsScreen = video.fillsScreen
        controls.details = { [weak self] in self?.details.text ?? "" }
        controls.onKeyboard = { [weak self] in self?.toggleKeyboard() }
        keyboardField.onText = { [weak self] character in
            guard let self else { return }
            // Return arrives as a newline, which is a key rather than a
            // character as far as the host is concerned.
            let key: StreamInput.Key = character.isNewline ? .enter : .character(character)
            input.tap(key, modifiers: controls.heldModifiers)
            controls.modifiersWereUsed()
        }
        keyboardField.onBackspace = { [weak self] in self?.input.tap(.backspace) }

        status.onRetry = { [weak self] in self?.retry() }
        status.onClose = { [weak self] in self?.leave() }

        // Keep the screen awake. A desktop being read gets no touches for
        // minutes at a time, and the screen going dark mid-sentence is the
        // most obvious possible failure.
        UIApplication.shared.isIdleTimerDisabled = true

        watchTheApp()
        render()
    }

    /// Connect once the view has the size it is going to have.
    ///
    /// Not from `viewDidLoad`: the host is asked for a stream the shape of
    /// this view, and in `viewDidLoad` the view is still whatever size the
    /// grid was — portrait, on a phone. Asking then gets a portrait desktop
    /// on a landscape screen, which is the letterboxed strip this whole
    /// feature exists to avoid.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasConnected else { return }
        hasConnected = true
        connect()
    }

    /// Ask to be landscape.
    ///
    /// `supportedInterfaceOrientations` alone is enough on a phone and is
    /// not on an iPad, where **nothing is**. iPadOS ignores an orientation
    /// request from any app that supports multitasking, and on iPadOS 26
    /// — which puts every app in a resizable window — it ignores
    /// `UIRequiresFullScreen` too. Measured: an iPad Pro 13-inch opens a
    /// desktop in a 1032x1376 portrait view with the plist key set and
    /// without it.
    ///
    /// So this is a request, and the answer to its being refused is not to
    /// force it but to ask the host for a stream the shape of the view
    /// there really is — see `wantedSize`. A portrait desktop that fills
    /// an iPad beats a landscape one squashed into it.
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard let scene = view.window?.windowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in
            // Refused in Slide Over, where nothing can be full screen
            // anyway. The picture still arrives; it is simply the shape of
            // the slot it is in.
        }
    }

    deinit {
        UIApplication.shared.isIdleTimerDisabled = false
        NotificationCenter.default.removeObserver(self)
    }

    // -------------------------------------------------------- connecting

    private func connect() {
        attempt += 1
        let mine = attempt
        progress = StreamProgress()
        waking = nil
        attemptStartedAt = ProcessInfo.processInfo.systemUptime
        render()

        #if DEBUG
            if let previewScreen {
                showPreview(previewScreen)
                return
            }
        #endif

        Task { [weak self] in await self?.launch(mine) }
    }

    /// One attempt at starting a stream, including waiting for a machine
    /// that was asleep.
    ///
    /// A loop rather than a recursive `connect()` because the two things a
    /// retry must *not* reset are the ones `connect()` resets: the progress,
    /// so the view stays on the connecting screen rather than flashing
    /// through it, and ``waking``, which is where the deadline lives. See
    /// ``HostWaking`` for what the retrying is for.
    ///
    /// Never two launches at once: this is one task, each try is awaited,
    /// and `attempt` abandons the whole loop the moment anything else starts
    /// or the screen is closed.
    private func launch(_ mine: Int) async {
        while true {
            guard mine == attempt, !hasLeft else { return }
            do {
                // What the host will stream at for a screen this size. It
                // answers with the nearest it can manage, which on a host
                // that cannot size a stream at all is its own monitor — and
                // that is still the size to ask for, because it is what will
                // be encoded.
                //
                // Not answering is not a reason to give up: a machine whose
                // Dusk is closed, or whose firewall passes only the stream,
                // still streams. 1080p is a size every host can encode.
                //
                // Asked again before *every* try, not just the first: on a
                // Mac this is the request that wakes the display, and the
                // display going back to sleep between tries is the failure
                // being waited out in the first place.
                let screen = try? await dusk.hostScreen(machine.address, fitting: wantedSize)
                guard mine == attempt, !hasLeft else { return }
                if let os = screen?.os { hostOS = os }
                // 1080p is a size every host can encode — and one an AMD
                // card on Linux pads, which is why the codec offer is
                // decided from the answer rather than fixed.
                let answered = screen.map { ($0.width, $0.height) } ?? (1920, 1080)
                let settings = StreamSettings.forStream(
                    size: answered,
                    network: .seen(address: machine.address, rttMs: machine.rttMs),
                    videoFormats: StreamSettings.formats(forAnswered: answered, hostOS: hostOS))
                self.settings = settings

                let target = StreamTarget(
                    address: machine.address,
                    identity: identity,
                    serverCertPem: machine.serverCertPem)
                let extra = String(cString: LiGetLaunchUrlQueryParameters())
                // Before the request, not after its answer: the answer is
                // the part that can go missing, and from here on there may
                // be a session on that host whatever comes back.
                grace.launchSent()
                let session = try await dusk.beginStream(target, settings, extraQuery: extra)
                guard mine == attempt else {
                    // Closed while the host was starting it. Nobody else is
                    // going to tell the host; an attempt that was merely
                    // replaced will rejoin this session instead.
                    //
                    // Counted as open again first: leaving already sent one
                    // cancel, and it can have reached the host *before* this
                    // launch did, with nothing yet to close.
                    if hasLeft {
                        grace.launchSent()
                        closeTheSession()
                    }
                    return
                }
                self.session = session

                // Which name Super goes by over there, so the key is labelled
                // with the word on the keyboard somebody is used to.
                controls.metaKeyName = (hostOS?.lowercased() == "macos") ? "Cmd" : "Win"

                start(session, settings)
                return
            } catch {
                guard mine == attempt, !hasLeft else {
                    // Left while the launch was in flight, and it may have
                    // worked anyway. Nothing else will close it.
                    if hasLeft {
                        // Unanswered may still have started, after the cancel
                        // that leaving sent.
                        if case DuskError.timedOut = error { grace.launchSent() }
                        closeTheSession()
                    }
                    return
                }
                switch wakingDecision(after: error) {
                case .waitAndRetry(let after):
                    progress.isWaking()
                    render()
                    try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                    continue
                case .gaveUpWaking:
                    progress.failed(.didNotWake)
                    render()
                    return
                case .report:
                    progress.failed(StreamFailure.from(error))
                    render()
                    return
                }
            }
        }
    }

    /// What the stream is doing, for the tray's Details panel.
    ///
    /// Built fresh each time rather than kept, so nothing here can go stale
    /// — a panel that was right when the tray opened is exactly the panel
    /// that would have made the Windows session look fine.
    private var details: StreamDetails {
        var details = StreamDetails()
        details.width = session?.width ?? settings?.width ?? 0
        details.height = session?.height ?? settings?.height ?? 0
        details.offered = settings?.videoFormats ?? []
        details.codec = renderer.flatMap { StreamDetails.Codec(mask: $0.duskVideoFormat()) }
        details.connectionStarted = connectionStarted
        details.stage = lastStage
        details.stageFinished = lastStageFinished
        details.stageSeconds =
            lastStage == nil ? 0 : ProcessInfo.processInfo.systemUptime - lastStageAt
        details.touchesSeen = video.touchesSeen
        let tally = input.tallySoFar
        details.inputOffered = tally.offered
        details.inputAccepted = tally.accepted
        details.inputRefused = tally.refused
        details.lastRefusal = tally.lastRefusal
        details.audioStarted = DuskAudioRenderer.started()
        return details
    }

    /// Whether to wait this failure out, keeping one decision per attempt.
    ///
    /// The budget runs from when the attempt started, not from this
    /// failure: the first launch's own thirty seconds of waiting for an
    /// answer are part of the minute or two being waited out, and starting
    /// the clock afterwards would spend it twice.
    ///
    /// `systemUptime` rather than a date, because this is a duration and a
    /// clock that moves — a time zone, an NTP step — must not end the wait
    /// or extend it.
    private func wakingDecision(after error: Error) -> HostWaking.Next {
        if waking == nil {
            waking = HostWaking(hostOS: hostOS, startedAt: attemptStartedAt)
        }
        return waking?.after(
            HostWaking.Outcome(error), at: ProcessInfo.processInfo.systemUptime) ?? .report
    }

    /// What size to ask the host for: this view, in real pixels.
    ///
    /// The *view*, not the panel, and the difference is an iPad. A phone
    /// rotates to landscape on a view controller's say-so and the two are
    /// the same thing; an iPad that can be put in Split View does not, so
    /// `requestGeometryUpdate` above is a request rather than a guarantee
    /// and the view may honestly be portrait. Asking for the panel's
    /// landscape size then gets a wide desktop squashed into a tall view,
    /// which is worse than a portrait desktop that fills it.
    ///
    /// Real pixels, because `bounds` is points: a host told 1032x1376 would
    /// stream a picture a quarter of the size of the screen it is going to.
    /// Falls back to the panel if the view has no size yet, which is a
    /// window that has not been laid out and not something to refuse over.
    ///
    /// The *picture's* area rather than the view's, so what comes back is
    /// the shape of the space the picture may actually use. A host asked for
    /// the view's shape and then fitted inside the display's rounded corners
    /// would have bars at two edges on top of the corners, which is the
    /// thing this whole screen exists to avoid.
    ///
    /// And aligned, so an encoder that pads does not: see
    /// ``EncoderSize/aligned(width:height:)``. The host may still answer
    /// something else and the codec offer handles that; asking for a size
    /// nobody has to pad is the half that costs nothing.
    private var wantedSize: (width: UInt32, height: UInt32) {
        let scale = view.window?.screen.scale ?? UIScreen.main.scale
        let area = video.contentRect
        let width = UInt32(max(0, area.width * scale))
        let height = UInt32(max(0, area.height * scale))
        var wanted = StreamSettings.devicePanel
        if width > 0, height > 0 {
            // A phone always ends up landscape here, even if it is still
            // turning.
            wanted =
                traitCollection.userInterfaceIdiom == .phone
                ? (max(width, height), min(width, height))
                : (width, height)
        }
        return EncoderSize.aligned(width: wanted.width, height: wanted.height)
    }

    /// Hand the session to the streaming client.
    private func start(_ session: StreamSession, _ settings: StreamSettings) {
        guard let riKey = session.riKeyBytes else {
            progress.failed(StreamFailure(reason: "Dusk could not read this machine's reply."))
            render()
            return
        }

        let config = StreamConfiguration()
        config.host = machine.address
        config.httpsPort = Dusk.tlsPort
        config.appVersion = session.appVersion
        config.gfeVersion = session.gfeVersion
        config.rtspSessionUrl = session.rtspSessionUrl
        config.serverCodecModeSupport = session.serverCodecModeSupport
        config.width = Int32(session.width)
        config.height = Int32(session.height)
        config.frameRate = Int32(session.fps)
        config.bitRate = Int32(settings.bitrateKbps)
        config.riKey = riKey
        config.riKeyId = session.riKeyId
        config.audioConfiguration = Int32(bitPattern: session.audioConfiguration)
        config.supportedVideoFormats = settings.videoFormats.rawValue
        // A desktop being read, not a game: one frame of latency to smooth
        // jitter is the wrong trade when the picture is mostly still.
        config.useFramePacing = false
        config.optimizeGameSettings = false
        config.playAudioOnPC = false
        config.multiController = false

        video.hostSize = (session.width, session.height)

        // Always by way of the main queue, in order: these arrive on the
        // library's threads, and `progress` is not something two threads may
        // write at once.
        let mine = attempt
        let update = { [weak self] (change: @escaping (inout StreamProgress) -> Void) in
            DispatchQueue.main.async {
                guard let self, mine == self.attempt else { return }
                change(&self.progress)
                self.render()
            }
        }
        let callbacks = StreamCallbacks()
        callbacks.onStarted = { [weak self] in
            DispatchQueue.main.async {
                guard let self, mine == self.attempt else { return }
                self.connectionStarted = true
            }
        }
        callbacks.onStage = { [weak self] stage in
            update { $0.stage(stage) }
            DispatchQueue.main.async {
                guard let self, mine == self.attempt else { return }
                self.lastStage = stage
                self.lastStageFinished = false
                self.lastStageAt = ProcessInfo.processInfo.systemUptime
            }
        }
        callbacks.onStageDone = { [weak self] stage in
            DispatchQueue.main.async {
                guard let self, mine == self.attempt, self.lastStage == stage else { return }
                self.lastStageFinished = true
            }
        }
        callbacks.onVideo = { [weak self] in
            // Remembered beyond `progress`, which a retry resets: whether
            // this screen ever showed a picture is what decides whether
            // leaving closes the session.
            DispatchQueue.main.async { self?.sawPicture = true }
            update { $0.sawVideo() }
        }
        callbacks.onStageFailed = { stage, code in
            update { $0.failed(StreamFailure.fromStageFailed(stage, code: code)) }
        }
        callbacks.onTerminated = { [weak self] code in
            update { $0.connectionTerminated(code: code) }
            // A graceful end that reaches this attempt is the *host*
            // closing the session — our own stop bumps `attempt` first, so
            // it never gets here. There is nothing left to cancel, and
            // asking anyway earns a refusal and a notice about a session
            // that is already gone.
            guard code == StreamFailure.gracefulTermination else { return }
            DispatchQueue.main.async {
                guard let self, mine == self.attempt else { return }
                self.grace.closed()
            }
        }
        callbacks.onLaunchFailed = { why in update { $0.failed(StreamFailure(reason: why)) } }
        self.callbacks = callbacks

        let renderer = VideoDecoderRenderer(
            view: video, callbacks: callbacks, useFramePacing: config.useFramePacing)
        self.renderer = renderer

        // `-initWithConfig:…` returns `id`, which Swift reads as failable.
        // It never actually returns nil, but the alternative to handling it
        // is a `!` that would crash rather than say anything.
        guard let connection = Connection(
            config: config, renderer: renderer, connectionCallbacks: callbacks)
        else {
            progress.failed(StreamFailure(reason: "Dusk could not start the stream."))
            render()
            return
        }
        self.connection = connection
        input.start()
        // `Connection` is an NSOperation and blocks for the length of the
        // session, so it gets a queue of its own rather than the main one.
        let queue = OperationQueue()
        connectionQueue = queue
        queue.addOperation(connection)
    }

    private func retry() {
        tearDownConnection()
        connect()
    }

    // ---------------------------------------------------------- the state

    /// Draw whatever state the session is in now.
    ///
    /// One function and one source of truth. Every transition arrives from
    /// somewhere else — the bridge, a C callback on the library's own
    /// thread, the app being put away — and the version of this that set
    /// labels from each callsite showed a spinner over a live picture.
    private func render() {
        let paint = { [weak self] in
            guard let self else { return }
            switch progress.state {
            case .connecting(let stage):
                status.showConnecting(to: machine.name, stage: stage)
                video.isHidden = true
                controls.isHidden = true
            case .waking:
                status.showWaking(to: machine.name)
                video.isHidden = true
                controls.isHidden = true
            case .streaming:
                status.hide()
                video.isHidden = false
                controls.isHidden = false
            case .failed(let failure):
                status.showFailure(failure, machine: machine.name)
                video.isHidden = true
                controls.isHidden = true
                endKeyboard()
            case .ended:
                // Nothing to show: the grid is behind this view and going
                // back to it is the whole of what "ended" means.
                leave()
            }
            setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
        if Thread.isMainThread {
            paint()
        } else {
            DispatchQueue.main.async(execute: paint)
        }
    }

    // ------------------------------------------------------------- ending

    /// Stop the stream and go back to the grid.
    ///
    /// The order matters and each step is here for a reason: let go of
    /// anything held *before* the connection closes, or the host keeps a
    /// button down; close the session on the host where that is what was
    /// asked for; and only then dismiss.
    ///
    /// # Leaving on purpose ends the session
    ///
    /// Measured, and it cost somebody a monitor: a phone left a session on a
    /// Windows host, the host kept it open, and because the session was
    /// still up Sunshine never restored the displays it had changed for it.
    /// The real screen stayed off.
    ///
    /// So every way out of this screen — Disconnect, Close, Cancel — closes
    /// the session, which is what the desktop settled on at v0.3.75. A
    /// connection that *drops* is the other case and does not come through
    /// here: nothing leaves this screen on its own, so what a drop leaves
    /// behind is still there for Try again to rejoin.
    private func leave() {
        guard !hasLeft else { return }
        hasLeft = true
        awayTask?.end()
        awayTask = nil
        video.releaseEverything()
        tearDownConnection()
        closeTheSession()
        UIApplication.shared.isIdleTimerDisabled = false
        endKeyboard()
        dismiss(animated: true)
        onFinished?()
    }

    private func tearDownConnection() {
        // Anything still on its way belongs to a connection that is over.
        attempt += 1
        input.stop()
        // Cancelled as well as terminated: one still waiting its turn has
        // nothing to terminate yet, and would start after this.
        connection?.cancel()
        lastStage = nil
        lastStageFinished = false
        if let connection {
            // `LiStopConnection` runs on a queue of its own, so this
            // returns long before the client has actually let go. Anything
            // that has to happen *after* it — a `/cancel` — waits on this.
            clientIsStopped = false
            connection.terminateThen { [weak self] in
                DispatchQueue.main.async { self?.clientStopped() }
            }
        }
        connectionStarted = false
        connection = nil
        connectionQueue = nil
        renderer = nil
        callbacks = nil
        video.removePicture()
    }

    private func clientStopped() {
        clientIsStopped = true
        let waiting = whenClientStops
        whenClientStops = []
        for resume in waiting { resume() }
    }

    /// Something to await that ends when the streaming client has let go.
    ///
    /// With a limit: a stop that never finishes must not mean a session
    /// never closed, and three seconds is far longer than it takes.
    private func whenTheClientHasLetGo() -> () async -> Void {
        { [weak self] in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async {
                    guard let self, !self.clientIsStopped else {
                        continuation.resume()
                        return
                    }
                    let once = Once()
                    self.whenClientStops.append { once.run { continuation.resume() } }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        once.run { continuation.resume() }
                    }
                }
            }
        }
    }

    /// `/cancel`, properly: held awake, tried more than once, and checked.
    ///
    /// See ``SessionCloser`` for why each of those is here. It outlives this
    /// screen on purpose — by the time a host answers, the view is usually
    /// gone — so anything it has to say goes to the grid instead.
    private func closeTheSession() {
        guard grace.leaving() == .cancel, let settings else { return }
        grace.closed()
        let target = StreamTarget(
            address: machine.address, identity: identity, serverCertPem: machine.serverCertPem)
        SessionCloser(
            target: target, settings: settings, dusk: dusk, machine: machine.name,
            notice: onNotice
        ).close(after: whenTheClientHasLetGo())
    }

    // --------------------------------------------------------- the keyboard

    private func toggleKeyboard() {
        if keyboardField.isFirstResponder {
            endKeyboard()
        } else {
            keyboardField.becomeFirstResponder()
        }
    }

    private func endKeyboard() {
        keyboardField.resignFirstResponder()
    }

    /// A hardware keyboard on an iPad, which comes nearly free: `UIKey` is
    /// what the vendored translator already takes.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, input.hardwareKey(key, down: true) { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, input.hardwareKey(key, down: false) { handled = true }
        }
        if !handled { super.pressesEnded(presses, with: event) }
    }

    // ------------------------------------------------- away and back again

    /// iOS suspends a backgrounded app, which stops the decoder and lets the
    /// stream time out. There is no keeping it alive, so the honest thing is
    /// to end it cleanly on the way out and rejoin on the way back in —
    /// which works because the host is still running the session and
    /// `/resume` is what rejoins one.
    private func watchTheApp() {
        let centre = NotificationCenter.default
        centre.addObserver(
            self, selector: #selector(wentAway),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        centre.addObserver(
            self, selector: #selector(cameBack),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        centre.addObserver(
            self, selector: #selector(appIsGoing),
            name: UIApplication.willTerminateNotification, object: nil)
    }

    @objc private func wentAway() {
        // Connecting counts too: the launch or the handshake is suspended
        // half way, and would come back as a failure that is not one.
        guard !hasLeft, !progress.isOver else { return }
        interrupted = true
        wentAwayAt = ProcessInfo.processInfo.systemUptime
        // Let go of anything held first: a session suspended mid-drag leaves
        // the host's button down with nothing to release it.
        video.releaseEverything()
        tearDownConnection()
        // Not cancelled *yet*. The session staying open is what makes coming
        // straight back a resume rather than a relaunch, and a relaunch
        // throws away whatever was on the screen. But a session this device
        // started and did not come back to is a session nobody closes — see
        // `decideWhileAway`.
        progress = StreamProgress()

        awayTask = BackgroundTask(named: "Dusk stream away") { [weak self] in
            // iOS wants the time back. There is no later than this.
            self?.decideWhileAway(aboutToExpire: true)
        }
        // And the ordinary case, well inside the time iOS gives.
        DispatchQueue.main.asyncAfter(deadline: .now() + SessionGrace.patience) { [weak self] in
            self?.decideWhileAway(aboutToExpire: false)
        }
    }

    /// Whether a session should survive the app being away this long.
    ///
    /// Short absences keep it: a glance at a message and back is the common
    /// case, and resuming is what makes that seamless. Anything longer and a
    /// session this device started is closed, because an app that is not
    /// coming back is an app that will never close it — and on a host that
    /// changed its displays for the stream, that is a monitor left off.
    private func decideWhileAway(aboutToExpire: Bool) {
        guard interrupted, !hasLeft else {
            awayTask?.end()
            awayTask = nil
            return
        }
        let away = ProcessInfo.processInfo.systemUptime - wentAwayAt
        switch grace.away(for: away, aboutToExpire: aboutToExpire) {
        case .waitToComeBack:
            // Still worth keeping. The expiry handler is the backstop.
            return
        case .cancel:
            closeTheSession()
        case .nothingToCancel:
            break
        }
        awayTask?.end()
        awayTask = nil
    }

    @objc private func cameBack() {
        awayTask?.end()
        awayTask = nil
        guard interrupted, !hasLeft else { return }
        interrupted = false
        // If the session was closed while the app was away, `grace` is
        // back to nothing and this launches a fresh one — which is right:
        // there is nothing over there to resume.
        connect()
    }

    /// The app is being killed with a stream open.
    ///
    /// Best effort and blocking, because this is the last moment there is: a
    /// detached task started here dies with the process. A session left open
    /// by a client that is gone is the exact failure this is all about.
    @objc private func appIsGoing() {
        guard !hasLeft, grace.leaving() == .cancel, let settings else { return }
        grace.closed()
        let target = StreamTarget(
            address: machine.address, identity: identity, serverCertPem: machine.serverCertPem)
        SessionCloser(
            target: target, settings: settings, dusk: dusk, machine: machine.name, notice: nil
        ).closeBeforeTheAppGoes()
    }
}

#if DEBUG

    extension StreamViewController {
        /// Drive the view into one of its states with no host involved.
        ///
        /// Deliberately goes through `StreamProgress` and the real views
        /// rather than setting labels: a preview that drew the failure screen
        /// its own way would stop being evidence about the failure screen.
        func showPreview(_ screen: StreamPreview.Screen) {
            switch screen {
            case .connecting:
                progress.stage("RTSP handshake")
            case .waking:
                // The screen a sleeping Mac puts up, which is the one with
                // no host at all to produce it on demand.
                progress.isWaking()
            case .didNotWake:
                progress.failed(.didNotWake)
            case .failed:
                progress.failed(
                    StreamFailure(
                        reason: "No video arrived from this machine. Something between here and "
                            + "there is blocking it — a firewall on the host, or a network that "
                            + "does not pass its video ports."))
            case .unpaired:
                progress.failed(
                    StreamFailure.from(
                        DuskError.notPaired(
                            "This machine no longer recognises this device. Pair with it again.")))
            case .streaming, .keyboard:
                progress.sawVideo()
                showTestPattern()
                if screen == .keyboard {
                    // Both at once, because the question the screenshot
                    // answers is whether the keyboard and the controls fight
                    // over the same corner.
                    openPreviewControls()
                }
            }
            render()
        }

        private func showTestPattern() {
            // After a beat: the view is still at its pre-rotation size when
            // the preview starts, and a pattern drawn at that size and then
            // stretched into landscape has a grid that is no longer square —
            // which is the one thing the grid is there to show.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.drawTestPattern()
            }
        }

        private func drawTestPattern() {
            // Pretend the host answered exactly what it was asked for, which
            // is what a host with a virtual display does. The picture is
            // then the shape of the area it is fitted into, so Fit and Fill
            // are the only things that move it — which is the question these
            // screenshots are for.
            let host = wantedSize
            video.hostSize = host
            let size = video.picture.size
            let pattern = UIImageView(
                image: StreamPreview.testPattern(
                    size: size, label: "\(host.width)x\(host.height) \u{00B7} test pattern"))
            video.previewPicture = pattern
            // What the picture turns a finger into, over the top of it.
            showInputRecorder()
        }

        /// A running list of the ``PointerInput`` this view produced.
        ///
        /// The only way to see that a finger reaches the input path without a
        /// host on the other end: the question "does ordinary touch input
        /// get through hit-testing, the gesture recognizers and a full-screen
        /// presentation" has an answer a screenshot can carry.
        private func showInputRecorder() {
            let panel = DuskPanel()
            let label = UILabel()
            label.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            label.textColor = DuskInk.text
            label.numberOfLines = 0
            label.text = "touch the picture"
            label.accessibilityIdentifier = "stream-input-recorder"
            label.translatesAutoresizingMaskIntoConstraints = false
            panel.translatesAutoresizingMaskIntoConstraints = false
            panel.isUserInteractionEnabled = false
            view.addSubview(panel)
            panel.addSubview(label)
            NSLayoutConstraint.activate([
                panel.trailingAnchor.constraint(
                    equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
                panel.bottomAnchor.constraint(
                    equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
                panel.widthAnchor.constraint(equalToConstant: 230),
                label.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 10),
                label.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -10),
                label.topAnchor.constraint(equalTo: panel.topAnchor, constant: 8),
                label.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8),
            ])

            var seen: [String] = []
            video.recorder = { [weak self] event in
                seen.append(StreamPreview.describe(event))
                // The last few, newest last, so a screenshot reads in the
                // order the finger did them.
                seen = Array(seen.suffix(8))
                DispatchQueue.main.async {
                    label.text = seen.joined(separator: "\n")
                    self?.previewInputCount += 1
                }
            }

            // The tray's Details panel, with the pretend host's numbers in
            // it. The count is real — those events really were produced —
            // and the rest is what a working session would show, which is
            // the thing a screenshot of the tray has to be able to look
            // like.
            controls.details = { [weak self] in
                guard let self else { return "" }
                var details = StreamDetails()
                details.width = video.hostSize.width
                details.height = video.hostSize.height
                details.codec = .hevc
                details.connectionStarted = true
                details.stage = "input stream establishment"
                details.stageFinished = true
                details.touchesSeen = video.touchesSeen
                details.inputOffered = previewInputCount
                details.inputAccepted = previewInputCount
                details.audioStarted = DuskAudioRenderer.started()
                return details.text
            }
        }

        private func openPreviewControls() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.controlsForPreview.openForPreview()
                self?.showKeyboardForPreview()
            }
        }
    }

#endif

// ------------------------------------------------------------- callbacks

/// What the streaming library reports, as closures.
///
/// A class because the library wants an object conforming to its protocol,
/// and closures because everything it reports goes to one place. Every one
/// of these arrives on a thread inside the library, which is why
/// ``StreamViewController/render()`` checks what thread it is on rather than
/// assuming.
final class StreamCallbacks: NSObject, ConnectionCallbacks {
    var onStage: ((String) -> Void)?
    var onStageDone: ((String) -> Void)?
    var onStageFailed: ((String, Int32) -> Void)?
    var onTerminated: ((Int32) -> Void)?
    var onLaunchFailed: ((String) -> Void)?
    var onVideo: (() -> Void)?

    var onStarted: (() -> Void)?

    func connectionStarted() {
        onStarted?()
    }

    func connectionTerminated(_ errorCode: Int32) {
        onTerminated?(errorCode)
    }

    func stageStarting(_ stageName: UnsafePointer<CChar>?) {
        guard let stageName else { return }
        onStage?(String(cString: stageName))
    }

    func stageComplete(_ stageName: UnsafePointer<CChar>?) {
        // Was ignored. It is half the evidence: a stage that started and
        // never completed is the one that is stuck, and without this the
        // panel can only say which one began.
        guard let stageName else { return }
        onStageDone?(String(cString: stageName))
    }

    func stageFailed(_ stageName: UnsafePointer<CChar>?, withError errorCode: Int32, portTestFlags: Int32) {
        onStageFailed?(stageName.map { String(cString: $0) } ?? "", errorCode)
    }

    func launchFailed(_ message: String?) {
        onLaunchFailed?(message ?? "This machine would not start a stream.")
    }

    func videoContentShown() {
        onVideo?()
    }

    // Everything below is a game client's business. A desktop has no
    // controllers, no rumble and no HDR, and the protocol reports them
    // whether or not anybody asked.
    func rumble(_ controllerNumber: UInt16, lowFreqMotor: UInt16, highFreqMotor: UInt16) {}
    func rumbleTriggers(_ controllerNumber: UInt16, leftTrigger: UInt16, rightTrigger: UInt16) {}
    func setMotionEventState(_ controllerNumber: UInt16, motionType: UInt8, reportRateHz: UInt16) {}
    func setControllerLed(_ controllerNumber: UInt16, r: UInt8, g: UInt8, b: UInt8) {}
    func connectionStatusUpdate(_ status: Int32) {}
    func setHdrMode(_ enabled: Bool) {}
}

// -------------------------------------------------------------- controls

extension StreamViewController: StreamControlsDelegate {
    func controlsDidTapDisconnect(_ controls: StreamControls) {
        progress.ended(.disconnected)
        leave()
    }

    /// Fill the view, or fit inside the display's rounded corners.
    ///
    /// The picture changes at once, with its aspect ratio kept — the host is
    /// *not* asked for a new size. Asking means relaunching the session, so
    /// a few pixels of bar until the next connection is the better trade:
    /// the picture somebody wanted to see is still on the screen.
    func controlsDidToggleFillScreen(_ controls: StreamControls) {
        video.fillsScreen.toggle()
        controls.fillsScreen = video.fillsScreen
    }

    func controls(
        _ controls: StreamControls, didTap key: StreamInput.Key,
        modifiers: StreamInput.Modifiers
    ) {
        input.tap(key, modifiers: modifiers)
    }
}
