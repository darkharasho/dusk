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

        let endSession = DuskButton("End session", kind: .danger)
        endSession.addTarget(self, action: #selector(tappedEndSession), for: .touchUpInside)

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

        let stack = UIStackView(
            arrangedSubviews: [
                modifiers, keys, row([fill, typing]), row([disconnect, endSession]),
            ])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        tray.addSubview(stack)

        NSLayoutConstraint.activate([
            tray.leadingAnchor.constraint(equalTo: handle.leadingAnchor),
            tray.topAnchor.constraint(equalTo: handle.bottomAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: tray.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: tray.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: tray.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: tray.bottomAnchor, constant: -14),
        ])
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
