// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import UIKit

/// What is over the picture when there is no picture.
///
/// Three states and no fourth: connecting, which says what it is waiting on;
/// waking, which is a connecting that is going to take a while and says so;
/// and failed, which says why in words and offers Try again and Close. There
/// is no "connected" state here — a stream that is working is a picture with
/// nothing over it.
final class StreamStatusView: UIView {
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?

    private let panel = DuskPanel()
    private let title = UILabel()
    private let detail = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retry = DuskButton("Try again", kind: .primary)
    private let close = DuskButton("Close", kind: .ghost)
    /// The way out of a connect that is taking too long.
    ///
    /// Its own button rather than showing Close while connecting: this is a
    /// thing in progress being stopped, and "Cancel" is the word for that.
    /// Without it there was no way off this screen at all short of killing
    /// the app — a launch into a sleeping Mac can sit here for two minutes.
    private let cancel = DuskButton("Cancel", kind: .ghost)
    private let buttons = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = DuskInk.ground
        build()
    }

    required init?(coder: NSCoder) { nil }

    private func build() {
        title.font = DuskInk.label(24, weight: .black)
        title.textColor = DuskInk.text
        title.numberOfLines = 0

        detail.font = UIFont.systemFont(ofSize: 15)
        detail.textColor = DuskInk.textDim
        detail.numberOfLines = 0

        spinner.color = DuskInk.accent
        retry.addTarget(self, action: #selector(tappedRetry), for: .touchUpInside)
        close.addTarget(self, action: #selector(tappedClose), for: .touchUpInside)
        cancel.addTarget(self, action: #selector(tappedClose), for: .touchUpInside)

        buttons.axis = .horizontal
        buttons.spacing = 12
        buttons.addArrangedSubview(retry)
        buttons.addArrangedSubview(close)
        buttons.addArrangedSubview(cancel)

        let stack = UIStackView(arrangedSubviews: [spinner, title, detail, buttons])
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        panel.addSubview(stack)

        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Wide enough for a sentence and no wider: a reason that runs
            // the width of an iPad is a reason nobody reads.
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            panel.leadingAnchor.constraint(
                greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 24),
            panel.trailingAnchor.constraint(
                lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -22),
        ])
    }

    /// Connecting, and what it is waiting on.
    ///
    /// The stage is shown because the slow part varies: a host switching
    /// display mode takes seconds inside the launch, and a host on a poor
    /// network takes them in the handshake. Sentence-cased rather than
    /// shouted — the library's own stage names are things like "RTSP
    /// handshake".
    func showConnecting(to name: String, stage: String?) {
        isHidden = false
        spinner.isHidden = false
        spinner.startAnimating()
        title.text = "Connecting to \(name)"
        detail.text = stage.map { "\($0.prefix(1).capitalized)\($0.dropFirst())…" } ?? "Asking…"
        detail.textColor = DuskInk.textFaint
        showButtons(retry: false, close: false, cancel: true)
    }

    /// Connecting still, and the machine was asleep.
    ///
    /// A paragraph rather than a progress label, because what somebody needs
    /// to know is that nothing is wrong and roughly how long to give it. A
    /// spinner on its own for two minutes reads as a hang.
    func showWaking(to name: String) {
        isHidden = false
        spinner.isHidden = false
        spinner.startAnimating()
        title.text = "Waking \(name)"
        detail.text =
            "This machine was asleep. Dusk has woken its screen and is waiting for it to come "
            + "up, then it will try again. This can take a minute or two."
        detail.textColor = DuskInk.textDim
        showButtons(retry: false, close: false, cancel: true)
    }

    /// Failed, and why.
    func showFailure(_ failure: StreamFailure, machine name: String) {
        isHidden = false
        spinner.stopAnimating()
        spinner.isHidden = true
        title.text = failure.needsPairing ? "\(name) does not recognise this device" : "\(name) is not streaming"
        detail.text = failure.reason
        detail.textColor = DuskInk.textDim
        // No Try again where trying again cannot work. The button would do
        // the same thing and fail the same way, and offering it is worse
        // than saying what has to happen instead.
        showButtons(retry: failure.worthRetrying, close: true, cancel: false)
    }

    private func showButtons(retry wantsRetry: Bool, close wantsClose: Bool, cancel wantsCancel: Bool) {
        buttons.isHidden = !(wantsRetry || wantsClose || wantsCancel)
        retry.isHidden = !wantsRetry
        close.isHidden = !wantsClose
        cancel.isHidden = !wantsCancel
    }

    func hide() {
        isHidden = true
        spinner.stopAnimating()
    }

    @objc private func tappedRetry() { onRetry?() }
    @objc private func tappedClose() { onClose?() }
}
