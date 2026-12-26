// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here.
import UIKit

#if DEBUG

    /// The stream's screens, without a host.
    ///
    /// Why this exists: every state the stream view can be in — connecting,
    /// waking, failed, streaming, the keyboard — is a state that otherwise
    /// needs a paired machine on the same network to see at all, and two of
    /// them need that machine to misbehave in a particular way. That makes
    /// the screens somebody has to look at the screens nobody can look at,
    /// and it is how a layout that is wrong on an iPhone and right on an iPad
    /// gets shipped.
    ///
    /// `#if DEBUG`, so none of it is in a release build. Driven by a launch
    /// argument rather than a scheme setting so it works from the command
    /// line:
    ///
    /// ```sh
    /// xcrun simctl launch <device> com.darkharasho.dusk -dusk-stream-preview streaming
    /// ```
    ///
    /// The picture is a generated test pattern, not a recording: what is being
    /// checked is the chrome over it, and a pattern makes it obvious at a
    /// glance that the picture is filling the panel edge to edge.
    enum StreamPreview {
        enum Screen: String {
            case connecting, waking, failed, didNotWake, unpaired, streaming, keyboard
            /// Streaming a session this device *joined*, which is the only
            /// one whose tray offers End session.
            case joined
        }

        /// Which screen was asked for, if any.
        static var asked: Screen? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-dusk-stream-preview"),
                index + 1 < arguments.count
            else { return nil }
            return Screen(rawValue: arguments[index + 1])
        }

        /// Put the asked-for screen up over whatever is there.
        static func present(from presenter: UIViewController) {
            guard let screen = asked else { return }
            let controller = StreamViewController(
                machine: StreamMachine(
                    address: "192.168.1.50", name: "Workshop", rttMs: 2, serverCertPem: nil),
                dusk: Dusk(),
                identity: Identity(certPem: "", keyPem: "", uniqueID: ""),
                preview: screen)
            presenter.present(controller, animated: false)
        }

        /// One pointer event, short enough to read eight of at once.
        static func describe(_ event: PointerInput) -> String {
            switch event {
            case .move(let dx, let dy): "move \(dx),\(dy)"
            case .moveTo(let x, let y, let w, let h): "moveTo \(x),\(y) of \(w)x\(h)"
            case .scroll(let amount): "scroll \(amount)"
            case .scrollHorizontally(let amount): "scrollH \(amount)"
            case .press(let button): "press \(button)"
            case .release(let button): "release \(button)"
            case .click(let button): "click \(button)"
            }
        }

        /// A test pattern the shape of the view.
        ///
        /// Colour bars with a grid over them and the size written on it. The
        /// bars show the ink is not being mangled, the grid shows the aspect
        /// ratio is not, and the size is what tells you whether the host was
        /// asked for the panel's own shape.
        static func testPattern(size: CGSize, label: String) -> UIImage {
            UIGraphicsImageRenderer(size: size).image { context in
                let bars: [UIColor] = [
                    .white, UIColor(red: 0.75, green: 0.75, blue: 0, alpha: 1),
                    UIColor(red: 0, green: 0.75, blue: 0.75, alpha: 1),
                    UIColor(red: 0, green: 0.75, blue: 0, alpha: 1),
                    UIColor(red: 0.75, green: 0, blue: 0.75, alpha: 1),
                    UIColor(red: 0.75, green: 0, blue: 0, alpha: 1),
                    UIColor(red: 0, green: 0, blue: 0.75, alpha: 1), .black,
                ]
                let barWidth = size.width / CGFloat(bars.count)
                for (index, colour) in bars.enumerated() {
                    colour.setFill()
                    context.fill(
                        CGRect(
                            x: CGFloat(index) * barWidth, y: 0, width: barWidth,
                            height: size.height * 0.72))
                }
                DuskInk.ground.setFill()
                context.fill(
                    CGRect(
                        x: 0, y: size.height * 0.72, width: size.width, height: size.height * 0.28))

                UIColor(white: 1, alpha: 0.25).setStroke()
                let path = UIBezierPath()
                var x: CGFloat = 0
                while x < size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += size.width / 16
                }
                var y: CGFloat = 0
                while y < size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += size.width / 16
                }
                path.lineWidth = 1
                path.stroke()

                let text = label as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: DuskInk.label(28, weight: .black),
                    .foregroundColor: DuskInk.accent,
                ]
                let measured = text.size(withAttributes: attributes)
                text.draw(
                    at: CGPoint(
                        x: (size.width - measured.width) / 2,
                        y: size.height * 0.72 + (size.height * 0.28 - measured.height) / 2),
                    withAttributes: attributes)
            }
        }
    }

#endif
