import UIKit

/// The design language, for the one screen that is not a web page.
///
/// Everything else in this app is the React grid under `src/phone`, which
/// gets its look from `@axiapps/axi-design` for free. The stream cannot be a
/// web page — it is a decoder writing into a `CALayer` — so the few controls
/// over it have to restate the language in UIKit.
///
/// **These values are copied from `axi-design/src/tokens.css` and have to
/// stay in step with it.** That is a real cost and it is the cheaper of two:
/// the alternative is a web view over the video for a toolbar with six
/// buttons on it, which would put a compositor between a finger and the
/// pointer it is meant to move.
///
/// `MastheadView` carries its own copy for the same reason, and of
/// different tokens — `--axi-bg` where this holds `--axi-ground`. They are
/// not duplicates to merge; they are two places that have to be checked
/// when the language changes.
enum DuskInk {
    /// `--axi-ground`: the page itself.
    static let ground = UIColor(red: 0x15 / 255, green: 0x18 / 255, blue: 0x1d / 255, alpha: 1)
    /// `--axi-surface`: a panel raised off the page.
    static let surface = UIColor(red: 0x22 / 255, green: 0x27 / 255, blue: 0x31 / 255, alpha: 1)
    /// `--axi-surface-raised`: something raised off a panel.
    static let surfaceRaised = UIColor(red: 0x2b / 255, green: 0x31 / 255, blue: 0x3d / 255, alpha: 1)
    /// `--axi-ink-line`: the outline every raised element is drawn with.
    static let line = UIColor(red: 0x0c / 255, green: 0x0e / 255, blue: 0x12 / 255, alpha: 1)
    static let text = UIColor(red: 0xf4 / 255, green: 0xf6 / 255, blue: 0xf9 / 255, alpha: 1)
    static let textDim = UIColor(red: 0xa7 / 255, green: 0xb0 / 255, blue: 0xbe / 255, alpha: 1)
    static let textFaint = UIColor(red: 0x7c / 255, green: 0x86 / 255, blue: 0x95 / 255, alpha: 1)
    /// `--axi-accent`: Axi Gold, which Dusk leaves at the language's default.
    static let accent = UIColor(red: 0xff / 255, green: 0xc5 / 255, blue: 0x3d / 255, alpha: 1)
    static let danger = UIColor(red: 0xff / 255, green: 0x52 / 255, blue: 0x52 / 255, alpha: 1)

    /// `--axi-border-control` and `--axi-offset-control`: a hard outline and
    /// a hard shadow offset by the same amount. No blur and no radius — the
    /// language has `--axi-radius: 0` and means it.
    static let border: CGFloat = 3
    static let offset: CGFloat = 3

    /// `--axi-t-label`, roughly: the weight the language uses on controls.
    static func label(_ size: CGFloat = 15, weight: UIFont.Weight = .heavy) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight)
    }
}

/// A button drawn the way axi-design draws one.
///
/// Flat fill, hard black outline, hard black shadow offset down and right,
/// and nothing rounded. The shadow moves rather than fades on press, because
/// that is what the language does and because a touch target that only
/// changes colour is hard to be sure you hit.
final class DuskButton: UIButton {
    enum Kind: Equatable {
        /// `.axi-btn--primary`: the accent fill. One per screen.
        case primary
        /// `.axi-btn`: a surface fill. The default.
        case plain
        /// `.axi-btn--ghost`: an outline and nothing else.
        case ghost
        /// A primary in the danger ink, for Disconnect.
        case danger
    }

    private let kind: Kind

    init(_ title: String, kind: Kind = .plain, size: CGFloat = 15) {
        self.kind = kind
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        titleLabel?.font = DuskInk.label(size)
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.8
        layer.borderWidth = DuskInk.border
        layer.borderColor = DuskInk.line.cgColor
        layer.shadowColor = DuskInk.line.cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = 0
        layer.shadowOffset = CGSize(width: DuskInk.offset, height: DuskInk.offset)
        apply()
    }

    required init?(coder: NSCoder) { nil }

    /// The padding, as a size rather than as `contentEdgeInsets`.
    ///
    /// `contentEdgeInsets` is deprecated and, worse, documented as ignored
    /// once a button has a `UIButtonConfiguration` — so a button that gained
    /// one later would silently lose its padding. The language's buttons are
    /// flat fills with a hard outline and no configuration at all, so the
    /// padding is stated here where nothing can quietly drop it.
    override var intrinsicContentSize: CGSize {
        let inner = super.intrinsicContentSize
        return CGSize(width: inner.width + 32, height: inner.height + 22)
    }

    private func apply() {
        switch kind {
        case .primary:
            backgroundColor = DuskInk.accent
            setTitleColor(DuskInk.line, for: .normal)
        case .danger:
            backgroundColor = DuskInk.danger
            setTitleColor(DuskInk.line, for: .normal)
        case .plain:
            backgroundColor = DuskInk.surfaceRaised
            setTitleColor(DuskInk.text, for: .normal)
        case .ghost:
            backgroundColor = .clear
            setTitleColor(DuskInk.text, for: .normal)
            // And no shadow. A layer with a transparent fill casts its
            // shadow from its *contents*, so a ghost button with one gets a
            // black copy of its own label offset three points down and to
            // the right — which reads as a rendering fault, and did.
            layer.shadowOpacity = 0
        }
    }

    override var isHighlighted: Bool {
        didSet {
            // The shadow collapses under the button rather than fading: the
            // control looks pressed into the page, which is the language's
            // own idiom and is legible under a thumb.
            if kind != .ghost {
                layer.shadowOffset =
                    isHighlighted ? .zero : CGSize(width: DuskInk.offset, height: DuskInk.offset)
            }
            transform =
                isHighlighted
                ? CGAffineTransform(translationX: DuskInk.offset, y: DuskInk.offset) : .identity
        }
    }
}

/// A panel: a flat surface with the same hard outline and shadow.
final class DuskPanel: UIView {
    init(raised: Bool = false) {
        super.init(frame: .zero)
        backgroundColor = raised ? DuskInk.surfaceRaised : DuskInk.surface
        layer.borderWidth = 4  // `--axi-border-panel`
        layer.borderColor = DuskInk.line.cgColor
        layer.shadowColor = DuskInk.line.cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = 0
        layer.shadowOffset = CGSize(width: 6, height: 6)  // `--axi-offset-panel`
    }

    required init?(coder: NSCoder) { nil }
}
