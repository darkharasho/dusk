import UIKit

/// The brand and the tabs, in UIKit rather than in the page.
///
/// # Why this is not in the web view, where the rest of the design is
///
/// Because a pull has to move the list and leave the header alone, and in a
/// web view there is no way to do that. Both ways were built and measured on
/// a simulator against the real app:
///
/// - **A `position: fixed` masthead on the page's own scroller.** It stays
///   put while the page *scrolls*, and travels with the content the moment
///   the scroll view rubber-bands — which is exactly when a refresh control
///   is on screen. Screenshotted doing it.
/// - **The list in its own `overflow-y: auto` region.** WebKit does make a
///   native scroll view for one (`WKChildScrollView`, once the content is
///   tall enough to scroll), and a `UIRefreshControl` can be attached to it,
///   and it never fires: WebKit drives that scroll view from its own
///   scrolling tree and it does not rubber-band past the top for UIKit.
///
/// What is left is to put the header where the pull cannot reach it. The web
/// view starts below this strip, so its scroll view holds the list and
/// nothing else, and the control on it moves the list alone.
///
/// Keeping it faithful is the cost. The colours and the sizes here are the
/// design language's, copied rather than shared, and a change to the look of
/// the desktop's masthead has to be made twice.
@MainActor
final class MastheadView: UIView {
    /// Which tab is on. The page is told; the page does not decide.
    var onTab: ((String) -> Void)?

    private let machines = TabButton(title: "Machines")
    private let settings = TabButton(title: "Settings")

    /// `--axi-bg`, as `capacitor.config.ts` also spells it.
    static let background = UIColor(red: 0x0f / 255, green: 0x0f / 255, blue: 0x12 / 255, alpha: 1)
    /// `--axi-accent`.
    static let accent = UIColor(red: 0xff / 255, green: 0xc5 / 255, blue: 0x3d / 255, alpha: 1)
    static let dim = UIColor(red: 0x8b / 255, green: 0x93 / 255, blue: 0xa7 / 255, alpha: 1)
    private static let rule = UIColor(red: 0x23 / 255, green: 0x26 / 255, blue: 0x2e / 255, alpha: 1)

    /// What the strip is, below the status bar: the brand, a gap, the tabs,
    /// and a little air top and bottom. Fixed, so the controller can work
    /// out where the web view starts without laying anything out first.
    static let contentHeight: CGFloat = 10 + 40 + 12 + 44 + 10

    /// How tall the strip wants to be, given the unsafe area above it.
    static func height(forTopInset inset: CGFloat) -> CGFloat {
        inset + contentHeight
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Self.background

        let mark = CrescentView()
        mark.translatesAutoresizingMaskIntoConstraints = false
        mark.backgroundColor = .clear

        let name = UILabel()
        name.text = "Dusk"
        name.font = .systemFont(ofSize: 22, weight: .bold)
        name.textColor = .white

        let tagline = UILabel()
        tagline.attributedText = NSAttributedString(
            string: "ALL YOUR MACHINES",
            attributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: Self.dim,
                .kern: 1.3,
            ])

        let words = UIStackView(arrangedSubviews: [name, tagline])
        words.axis = .vertical
        words.spacing = 1

        let brand = UIStackView(arrangedSubviews: [mark, words])
        brand.axis = .horizontal
        brand.spacing = 12
        brand.alignment = .center

        let tabs = UIStackView(arrangedSubviews: [machines, settings])
        tabs.axis = .horizontal
        tabs.distribution = .fillEqually
        tabs.spacing = 6

        let column = UIStackView(arrangedSubviews: [brand, tabs])
        column.axis = .vertical
        column.spacing = 12
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)

        let hairline = UIView()
        hairline.backgroundColor = Self.rule
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)

        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 34),
            mark.heightAnchor.constraint(equalToConstant: 34),
            // The strip owns the unsafe area at the top, which is what the
            // page's own masthead used to do with `env(safe-area-inset-*)`.
            column.leadingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 18),
            column.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -18),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            column.heightAnchor.constraint(equalToConstant: Self.contentHeight - 20),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),
        ])

        machines.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
        settings.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
        select("machines")
    }

    required init?(coder: NSCoder) { nil }

    @objc private func tapped(_ sender: UIButton) {
        let tab = sender === settings ? "settings" : "machines"
        select(tab)
        onTab?(tab)
    }

    /// Show a tab as the one you are on, without telling anyone: for the
    /// page saying where it already is.
    func select(_ tab: String) {
        machines.on = tab != "settings"
        settings.on = tab == "settings"
    }

    /// One tab. Filled in the accent when it is the page you are on, which
    /// is how the language spells "here" — with the hard offset shadow the
    /// rest of its buttons have.
    ///
    /// The fill and the shadow are layers below the title rather than a
    /// background colour and a subview: a view's `backgroundColor` draws
    /// under its sublayers, so a shadow added as one covered the fill and
    /// left a black box with an amber edge.
    private final class TabButton: UIButton {
        private let shadow = CALayer()
        private let fill = CALayer()

        var on: Bool = false {
            didSet { restyle() }
        }

        init(title: String) {
            super.init(frame: .zero)
            setTitle(title, for: .normal)
            titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
            shadow.backgroundColor = UIColor.black.cgColor
            fill.backgroundColor = MastheadView.accent.cgColor
            layer.insertSublayer(shadow, at: 0)
            layer.insertSublayer(fill, at: 1)
            restyle()
        }

        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: 44)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // No implicit animation: the layers must move with the button,
            // not slide after it when the device is turned.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fill.frame = bounds
            shadow.frame = bounds.offsetBy(dx: 4, dy: 4)
            CATransaction.commit()
        }

        private func restyle() {
            setTitleColor(on ? .black : MastheadView.dim, for: .normal)
            fill.isHidden = !on
            shadow.isHidden = !on
            accessibilityValue = on ? "selected" : nil
        }
    }

    /// The mark: a crescent with the sun in its curve, the hour between day
    /// and night. The same two circles the page's SVG draws.
    private final class CrescentView: UIView {
        override func draw(_ rect: CGRect) {
            let side = min(rect.width, rect.height)
            let unit = side / 64
            func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> UIBezierPath {
                UIBezierPath(
                    ovalIn: CGRect(
                        x: (x - r) * unit, y: (y - r) * unit,
                        width: r * 2 * unit, height: r * 2 * unit))
            }
            // Cut the bite out by clipping, as the SVG's mask does. Filling
            // both circles even-odd also paints the part of the bite that
            // lies outside the moon: a white sliver down the right.
            let context = UIGraphicsGetCurrentContext()
            context?.saveGState()
            let outsideBite = UIBezierPath(rect: bounds)
            outsideBite.append(circle(40, 32, 20))
            outsideBite.usesEvenOddFillRule = true
            outsideBite.addClip()
            UIColor(red: 0xdc / 255, green: 0xe3 / 255, blue: 0xee / 255, alpha: 1).setFill()
            circle(30, 32, 23).fill()
            context?.restoreGState()
            MastheadView.accent.setFill()
            circle(40, 32, 10.5).fill()
        }
    }
}
