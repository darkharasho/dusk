// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import UIKit

/// Where ``PointerInput`` and key presses actually go.
///
/// The one place in the app that calls the streaming library's input
/// functions. Everything above it deals in values — which is what makes the
/// gesture rules testable — and this turns them into `LiSend…` calls.
///
/// Why it is a class and not free functions: the library's input functions
/// are process-global, so something has to be able to stop sending when a
/// session ends. A session that keeps sending after `LiStopConnection`
/// writes into a socket that is gone.
final class StreamInput {
    /// False once the session is over. Checked on every call rather than
    /// trusted to the caller: input arrives from touch callbacks and a key
    /// window, and both outlive a connection that failed.
    private(set) var isLive = false

    /// How long a synthetic click holds the button down.
    ///
    /// 100 ms, which is moonlight-ios's number. A press and release in the
    /// same millisecond is not a click as far as some hosts are concerned:
    /// the window manager sees the button go down and up inside one event
    /// loop turn and drops it.
    private static let clickHold: TimeInterval = 0.100

    /// A connection is up. Needed for every one, not just the first: trying
    /// again and coming back to the app both reuse this object.
    func start() {
        isLive = true
        tally.lock()
        offered = 0
        accepted = 0
        refused = 0
        lastRefusal = nil
        tally.unlock()
    }

    func stop() {
        isLive = false
    }

    // ------------------------------------------------------- what happened

    /// What the streaming library made of what was sent.
    ///
    /// Counted because a session on a Windows host produced a picture and no
    /// input at all, and from the phone there was nothing to look at. Every
    /// `LiSend…` answers; `-2` is "the input stream is not up", which is
    /// what a connection whose audio start blocked would give, because the
    /// input stream is started after the audio one. See ``StreamDetails``.
    private let tally = NSLock()
    /// How many events arrived here at all, counted *before* the gate.
    ///
    /// The number that tells a finger that did nothing from a finger that
    /// never arrived — which on a real device, with neither taps nor drags
    /// working, was the question nothing on the screen could answer.
    private var offered = 0
    private var accepted = 0
    private var refused = 0
    private var lastRefusal: Int32?

    /// A snapshot, safe to read from the main thread while clicks are being
    /// sent from another.
    var tallySoFar: (offered: Int, accepted: Int, refused: Int, lastRefusal: Int32?) {
        tally.lock()
        defer { tally.unlock() }
        return (offered, accepted, refused, lastRefusal)
    }

    /// Record one answer. Every call into the library goes through here.
    private func noted(_ result: Int32) {
        tally.lock()
        if result == 0 {
            accepted += 1
        } else {
            refused += 1
            lastRefusal = result
        }
        tally.unlock()
    }

    func send(_ events: [PointerInput]) {
        // Counted before the gate, deliberately. An event dropped here and
        // an event that never happened are the same thing from outside,
        // and telling them apart is the whole job of the Details panel.
        tally.lock()
        offered += events.count
        tally.unlock()
        guard isLive else { return }
        for event in events {
            switch event {
            case .move(let dx, let dy):
                noted(LiSendMouseMoveEvent(dx, dy))
            case .moveTo(let x, let y, let referenceWidth, let referenceHeight):
                // The reference is the picture's own size and the library
                // scales from it onto the host's real pixels, so nothing
                // here has to know what the host is streaming at.
                noted(LiSendMousePositionEvent(x, y, referenceWidth, referenceHeight))
            case .scroll(let amount):
                noted(LiSendHighResScrollEvent(amount))
            case .scrollHorizontally(let amount):
                noted(LiSendHighResHScrollEvent(amount))
            case .press(let button):
                noted(LiSendMouseButtonEvent(CChar(BUTTON_ACTION_PRESS), Self.code(button)))
            case .release(let button):
                noted(LiSendMouseButtonEvent(CChar(BUTTON_ACTION_RELEASE), Self.code(button)))
            case .click(let button):
                click(button)
            }
        }
    }

    /// Where a click's hundred milliseconds are spent.
    ///
    /// Serial, and its own. On the global pool each click occupied a thread
    /// for the whole hold, so a flurry of taps asked the system for a
    /// flurry of threads; serial also keeps two taps in the order they were
    /// made, which is what a real mouse does.
    private static let clicks = DispatchQueue(
        label: "com.darkharasho.dusk.clicks", qos: .userInteractive)

    /// A press, a wait, and a release — off the main thread.
    ///
    /// The wait is why this is not two calls in a row. Done on the main
    /// thread it would freeze the picture for a tenth of a second on every
    /// tap.
    private func click(_ button: PointerInput.Button) {
        let code = Self.code(button)
        Self.clicks.async { [weak self] in
            guard let self, isLive else { return }
            noted(LiSendMouseButtonEvent(CChar(BUTTON_ACTION_PRESS), code))
            Thread.sleep(forTimeInterval: Self.clickHold)
            guard isLive else { return }
            noted(LiSendMouseButtonEvent(CChar(BUTTON_ACTION_RELEASE), code))
        }
    }

    private static func code(_ button: PointerInput.Button) -> Int32 {
        switch button {
        case .left: BUTTON_LEFT
        case .right: BUTTON_RIGHT
        case .middle: BUTTON_MIDDLE
        }
    }

    // ------------------------------------------------------------- keyboard

    /// A key from the on-screen bar or a hardware keyboard.
    ///
    /// The codes are Windows virtual key codes, which is what the protocol
    /// carries whatever the host runs — Sunshine on Linux and macOS
    /// translates them at its end.
    enum Key {
        case escape, tab, backspace, enter, delete
        case left, right, up, down
        case home, end, pageUp, pageDown
        /// A character typed on the on-screen keyboard.
        case character(Character)

        /// The virtual key code, or nil for a character that has none.
        var code: Int16? {
            switch self {
            case .escape: 0x1B
            case .tab: 0x09
            case .backspace: 0x08
            case .enter: 0x0D
            case .delete: 0x2E
            case .left: 0x25
            case .up: 0x26
            case .right: 0x27
            case .down: 0x28
            case .home: 0x24
            case .end: 0x23
            case .pageUp: 0x21
            case .pageDown: 0x22
            case .character: nil
            }
        }
    }

    /// Which modifiers are being held by the on-screen bar.
    ///
    /// Sticky, because there is only one hand free: Ctrl is tapped, stays
    /// down, and the next key sends with it. A hardware keyboard carries its
    /// own modifiers and never touches this.
    struct Modifiers: OptionSet {
        let rawValue: Int32
        static let shift = Modifiers(rawValue: Int32(MODIFIER_SHIFT))
        static let ctrl = Modifiers(rawValue: Int32(MODIFIER_CTRL))
        static let alt = Modifiers(rawValue: Int32(MODIFIER_ALT))
        /// Command on a Mac host, Windows on a PC. One key, two names, and
        /// the UI shows whichever the host answered with.
        static let meta = Modifiers(rawValue: Int32(MODIFIER_META))
    }

    /// Tap a key: down, then up.
    func tap(_ key: Key, modifiers: Modifiers = []) {
        guard isLive else { return }

        if case .character(let character) = key {
            type(character, modifiers: modifiers)
            return
        }
        guard let code = key.code else { return }
        noted(LiSendKeyboardEvent(code, CChar(KEY_ACTION_DOWN), CChar(modifiers.rawValue)))
        noted(LiSendKeyboardEvent(code, CChar(KEY_ACTION_UP), CChar(modifiers.rawValue)))
    }

    /// A character from the on-screen keyboard.
    ///
    /// `KeyboardSupport` — vendored — does the translating, because mapping
    /// a Unicode scalar onto a virtual key code and a shift state is a table
    /// nobody should write twice. It wants a `UIKey`, which only arrives
    /// from a real keyboard, so the table is reached through its
    /// `translateKeyEvent:` entry point instead.
    private func type(_ character: Character, modifiers: Modifiers) {
        guard let utf16 = String(character).utf16.first else { return }

        let event = KeyboardSupport.translateKeyEvent(utf16, with: [])
        guard event.keycode != 0 else {
            // No key for it — an accent, an emoji. Send it as text instead,
            // which hosts take when no shortcut is being held.
            if modifiers.isEmpty {
                let text = String(character)
                text.withCString { noted(LiSendUtf8TextEvent($0, UInt32(text.utf8.count))) }
            }
            return
        }

        let combined = CChar(modifiers.rawValue | Int32(event.modifier))
        noted(LiSendKeyboardEvent(Int16(bitPattern: event.keycode), CChar(KEY_ACTION_DOWN), combined))
        noted(LiSendKeyboardEvent(Int16(bitPattern: event.keycode), CChar(KEY_ACTION_UP), combined))
    }

    /// A press from a hardware keyboard.
    ///
    /// iPad with a Magic Keyboard, which comes close to free: `UIKey` is
    /// exactly what the vendored translator takes, so this is a forward.
    func hardwareKey(_ key: UIKey, down: Bool) -> Bool {
        guard isLive else { return false }
        return KeyboardSupport.sendKeyEvent(key, down: down)
    }

    /// A scroll from a trackpad or a mouse wheel on iPad.
    func scroll(by delta: CGFloat) {
        guard isLive else { return }
        let amount = Int16(clamping: Int(delta * 10))
        guard amount != 0 else { return }
        noted(LiSendHighResScrollEvent(amount))
    }
}
