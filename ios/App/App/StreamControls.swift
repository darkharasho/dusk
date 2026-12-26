// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import UIKit

/// The small Dusk-styled control over a stream, and the keyboard it opens.
///
/// Deliberately small and deliberately at an edge. A desktop being read
/// fills the screen; anything permanent over it is covering something
/// someone wants to look at. So: one handle, and everything else behind it.
protocol StreamControlsDelegate: AnyObject {
    /// Leave the stream. The host keeps the session, so any machine can
    /// resume it.
    func controlsDidTapDisconnect(_ controls: StreamControls)
    /// Leave the stream *and* close it on the host.
    func controlsDidTapEndSession(_ controls: StreamControls)
    func controlsDidToggleFillScreen(_ controls: StreamControls)
    func controls(_ controls: StreamControls, didTap key: StreamInput.Key,
                  modifiers: StreamInput.Modifiers)
}

final class StreamControls: UIView {
    weak var delegate: StreamControlsDelegate?

    /// What Super is called on the host, which is not the same word
    /// everywhere. Set once the host has said which OS it runs; "Cmd" on a
    /// Mac and "Win" anywhere else, because a key labelled with the wrong
    /// name is a key nobody presses.
    var metaKeyName: String = "Win" {
        didSet { metaButton?.setTitle(metaKeyName, for: .normal) }
    }

    /// Whether the picture is filling the view. Set by the view controller,
    /// which owns the answer; the button says what tapping it would do
    /// rather than what is true now.
    var fillsScreen: Bool = false {
        didSet { paintFill() }
    }

    private let handle = DuskButton("Dusk", kind: .primary, size: 15)
    private let tray = DuskPanel()
    private var trayVisible = false
    private var metaButton: DuskButton?
    private var fillButton: DuskButton?
    private var endSessionButton: DuskButton?

    /// Whether the tray offers to close the session on the host as well as
    /// leaving it. Set by the view controller; see ``SessionHold``.
    var offersEndSession: Bool = false {
        didSet { endSessionButton?.isHidden = !offersEndSession }
    }
    private let scroll = UIScrollView()
    private let detail = UILabel()
    /// Holds the keys and the Details panel, one way up or the other. See
    /// ``arrangeTray()``.
    private let layout = UIStackView()
    /// Asked for a fresh ``StreamDetails`` while the tray is open. Set by
    /// the view controller, which is where the connection is.
    var details: (() -> String)?
    private var detailsTimer: Timer?
    /// Which modifiers are held. Sticky: there is one hand free, so Ctrl is
    /// tapped and stays down until the next key goes with it.
    private var held: StreamInput.Modifiers = []
    private var modifierButtons: [(StreamInput.Modifiers, DuskButton)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        buildHandle()
        buildTray()
        setTray(visible: false, animated: false)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        detailsTimer?.invalidate()
    }

    /// Only the controls themselves take touches; everything else falls
    /// through to the picture. Without this the whole overlay would swallow
    /// the trackpad.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        for subview in subviews where !subview.isHidden {
            if subview.frame.contains(point) { return true }
        }
        return false
    }

    // -------------------------------------------------------------- handle

    private func buildHandle() {
        handle.accessibilityLabel = "Stream controls"
        // Never squeezed by a tray that wants more room than there is: the
        // handle is how the tray is put away again, and the thing that is
        // allowed to give is the scrolling list of keys below it.
        handle.setContentCompressionResistancePriority(.required, for: .vertical)
        handle.addTarget(self, action: #selector(toggleTray), for: .touchUpInside)
        handle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(handle)
        NSLayoutConstraint.activate([
            handle.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 14),
            handle.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 14),
        ])
    }

    @objc private func toggleTray() {
        setTray(visible: !trayVisible, animated: true)
    }

    private func setTray(visible: Bool, animated: Bool) {
        trayVisible = visible
        let change = {
            self.tray.alpha = visible ? 1 : 0
            self.tray.isHidden = !visible
            // The handle stays put and stays visible: it is how the tray is
            // put away again, and a control that moves when you open it is a
            // control you have to look for twice.
            self.handle.alpha = visible ? 1 : 0.55
        }
        if animated {
            UIView.animate(withDuration: 0.16, animations: change)
        } else {
            change()
        }
        watchDetails(visible)
    }

    /// Keep the Details lines current, and only while anyone is looking.
    ///
    /// Every second: the counts move with every finger, and a panel that
    /// was right when the tray opened is the panel that would have made the
    /// Windows session look fine.
    private func watchDetails(_ visible: Bool) {
        detailsTimer?.invalidate()
        detailsTimer = nil
        guard visible else { return }
        refreshDetails()
        detailsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) {
            [weak self] _ in self?.refreshDetails()
        }
    }

    private func refreshDetails() {
        guard let details else { return }
        showDetails(details())
    }

    /// Put the tray away — after a key, or when the picture is tapped.
    func dismissTray() {
        guard trayVisible else { return }
        setTray(visible: false, animated: true)
    }

    // ---------------------------------------------------------------- tray

    private func buildTray() {
        tray.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tray)

        // Two outcomes, two buttons, as on the desktop. Leaving keeps the
        // session up for any machine to resume — which matters because
        // another device may be using it — and ending it is the one that
        // closes it. Only the second is marked dangerous now, because only
        // the second takes anything away.
        let disconnect = DuskButton("Disconnect")
        disconnect.addTarget(self, action: #selector(tappedDisconnect), for: .touchUpInside)

        // Shown only for a session this device *joined*, where Disconnect
        // leaves it running for whoever was already watching it. On a
        // session this device started, Disconnect closes it and a second
        // button that also closes it is two controls doing one thing.
        let endSession = DuskButton("End session", kind: .danger)
        endSession.addTarget(self, action: #selector(tappedEndSession), for: .touchUpInside)
        endSessionButton = endSession
        endSession.isHidden = !offersEndSession

        // Two rows, because the keys divide in two: the ones that are held
        // with something else, and the ones that do something on their own.
        let modifiers = row([
            modifier(.ctrl, "Ctrl"),
            modifier(.alt, "Alt"),
            modifier(.shift, "Shift"),
            meta(),
        ])
        let keys = row([
            key("Esc", .escape),
            key("Tab", .tab),
            key("←", .left),
            key("↑", .up),
            key("↓", .down),
            key("→", .right),
        ])

        let typing = DuskButton("Keyboard")
        typing.addTarget(self, action: #selector(tappedKeyboard), for: .touchUpInside)

        // Whether the picture clears the display's rounded corners. Here
        // rather than in Settings because it is a thing somebody decides
        // while looking at the picture it changes.
        let fill = DuskButton("Fill screen")
        fill.addTarget(self, action: #selector(tappedFill), for: .touchUpInside)
        fillButton = fill
        paintFill()

        // What the stream is actually doing, so a photograph of this panel
        // says which stage failed. See ``StreamDetails``; the text it
        // produces carries no address, no machine name and no key.
        detail.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        detail.textColor = DuskInk.textDim
        detail.numberOfLines = 0
        detail.accessibilityIdentifier = "stream-details"
        // Never squeezed: when the tray runs out of room it is the keys
        // that scroll, and four lines shown as one truncated line is the
        // one outcome this panel cannot have.
        detail.setContentCompressionResistancePriority(.required, for: .vertical)
        detail.setContentHuggingPriority(.required, for: .vertical)

        let stack = UIStackView(
            arrangedSubviews: [
                modifiers, keys, row([fill, typing]), row([disconnect, endSession]),
            ])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        // The keys scroll; Details does not. Four rows of keys and four
        // lines of Details do not fit beside an on-screen keyboard on a
        // phone held landscape, and of the two it is the keys that can be
        // reached by scrolling — Details is the thing somebody is asked to
        // photograph, so it is the thing that must always be whole.
        scroll.showsVerticalScrollIndicator = false
        scroll.addSubview(stack)

        // Beside the keys on a phone held landscape, under them everywhere
        // else. Four rows of keys and four lines of Details stacked come to
        // more than a landscape phone is tall, and the tray would then
        // either run under the on-screen keyboard or lose a row; side by
        // side it fits with room, and the tray is only half the width.
        layout.addArrangedSubview(scroll)
        layout.addArrangedSubview(detail)
        layout.alignment = .top
        layout.spacing = 12
        layout.translatesAutoresizingMaskIntoConstraints = false
        tray.addSubview(layout)
        arrangeTray()

        NSLayoutConstraint.activate([
            tray.leadingAnchor.constraint(equalTo: handle.leadingAnchor),
            tray.topAnchor.constraint(equalTo: handle.bottomAnchor, constant: 12),

            layout.leadingAnchor.constraint(equalTo: tray.leadingAnchor, constant: 14),
            layout.trailingAnchor.constraint(equalTo: tray.trailingAnchor, constant: -14),
            layout.topAnchor.constraint(equalTo: tray.topAnchor, constant: 14),
            layout.bottomAnchor.constraint(equalTo: tray.bottomAnchor, constant: -14),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            // The width is the keys'; only their height is ever cut short.
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        // As tall as it wants to be, and never past the keyboard or the
        // bottom of the screen.
        let wanted = scroll.heightAnchor.constraint(equalTo: stack.heightAnchor)
        wanted.priority = .defaultHigh
        wanted.isActive = true
        NSLayoutConstraint.activate([
            tray.bottomAnchor.constraint(
                lessThanOrEqualTo: keyboardLayoutGuide.topAnchor, constant: -12),
            tray.bottomAnchor.constraint(
                lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        arrangeTray()
    }

    /// Details beside the keys where there is no room under them.
    private func arrangeTray() {
        layout.axis = traitCollection.verticalSizeClass == .compact ? .horizontal : .vertical
    }

    /// Show what the stream is doing. Called while the tray is open.
    func showDetails(_ text: String) {
        detail.text = text
    }

    private func row(_ views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .horizontal
        stack.spacing = 8
        stack.distribution = .fillEqually
        return stack
    }

    private func key(_ title: String, _ which: StreamInput.Key) -> DuskButton {
        let button = DuskButton(title)
        button.addAction(
            UIAction { [weak self] _ in
                guard let self else { return }
                delegate?.controls(self, didTap: which, modifiers: held)
                clearModifiers()
            }, for: .touchUpInside)
        return button
    }

    private func modifier(_ which: StreamInput.Modifiers, _ title: String) -> DuskButton {
        let button = DuskButton(title)
        button.addAction(
            UIAction { [weak self] _ in self?.toggle(which) }, for: .touchUpInside)
        modifierButtons.append((which, button))
        return button
    }

    private func meta() -> DuskButton {
        let button = modifier(.meta, metaKeyName)
        metaButton = button
        return button
    }

    private func toggle(_ which: StreamInput.Modifiers) {
        if held.contains(which) {
            held.remove(which)
        } else {
            held.insert(which)
        }
        paintModifiers()
    }

    private func clearModifiers() {
        guard !held.isEmpty else { return }
        held = []
        paintModifiers()
    }

    /// A held modifier reads as held. Without this nobody can tell whether
    /// Ctrl is down, and Ctrl-C becomes a guess.
    private func paintModifiers() {
        for (which, button) in modifierButtons {
            let down = held.contains(which)
            button.backgroundColor = down ? DuskInk.accent : DuskInk.surfaceRaised
            button.setTitleColor(down ? DuskInk.line : DuskInk.text, for: .normal)
        }
    }

    /// The button names what it would do, not what is on: "Fill screen"
    /// while the picture is fitted inside the corners, and "Fit screen"
    /// while it is not.
    private func paintFill() {
        fillButton?.setTitle(fillsScreen ? "Fit screen" : "Fill screen", for: .normal)
    }

    @objc private func tappedFill() {
        delegate?.controlsDidToggleFillScreen(self)
    }

    @objc private func tappedDisconnect() {
        delegate?.controlsDidTapDisconnect(self)
    }

    @objc private func tappedEndSession() {
        delegate?.controlsDidTapEndSession(self)
    }

    @objc private func tappedKeyboard() {
        // The view controller owns the text input, because the responder
        // chain does and this view is not in it.
        onKeyboard?()
        dismissTray()
    }

    /// Open the on-screen keyboard. Set by the view controller.
    var onKeyboard: (() -> Void)?

    #if DEBUG
        /// Open the tray with no tap, for ``StreamPreview``.
        func openForPreview() {
            setTray(visible: true, animated: false)
        }
    #endif

    /// The modifiers currently held, for a character typed on the keyboard
    /// rather than tapped here.
    var heldModifiers: StreamInput.Modifiers { held }

    /// Let go of them, after one has been used.
    func modifiersWereUsed() {
        clearModifiers()
    }
}

/// An invisible field that exists to bring up the on-screen keyboard.
///
/// There is no other way: iOS shows a keyboard for a first responder that
/// takes text, and nothing else. What is typed into it is forwarded a
/// character at a time and never kept — this is a keyboard, not a text box,
/// and the host owns whatever is being typed into.
final class StreamKeyboardField: UIView, UIKeyInput {
    var onText: ((Character) -> Void)?
    var onBackspace: (() -> Void)?

    override var canBecomeFirstResponder: Bool { true }

    var hasText: Bool { false }

    func insertText(_ text: String) {
        // Return arrives as a newline; the host wants Enter, which the view
        // controller sends. Everything else goes through as typed.
        for character in text {
            onText?(character)
        }
    }

    func deleteBackward() {
        onBackspace?()
    }

    /// No autocorrect, no capitalisation, no predictive bar.
    ///
    /// All three would edit what is typed before the host sees it, and the
    /// host is where the text is actually going — autocorrecting somebody's
    /// shell command is the clearest possible example of a wrong answer.
    var autocorrectionType: UITextAutocorrectionType {
        get { .no }
        set {}
    }
    var autocapitalizationType: UITextAutocapitalizationType {
        get { .none }
        set {}
    }
    var spellCheckingType: UITextSpellCheckingType {
        get { .no }
        set {}
    }
    var smartQuotesType: UITextSmartQuotesType {
        get { .no }
        set {}
    }
    var smartDashesType: UITextSmartDashesType {
        get { .no }
        set {}
    }
    var keyboardAppearance: UIKeyboardAppearance {
        get { .dark }
        set {}
    }
}
