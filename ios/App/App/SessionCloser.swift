// DuskKit is not imported: `scripts/wire-ios-project.rb` compiles its
// *sources* into this target, so its types are already here. An
// `import DuskKit` would look for a module that does not exist.
import UIKit

/// A slice of time iOS will not suspend the app in the middle of.
///
/// Wrapped because the identifier has to be ended exactly once, from two
/// places — when the work finishes, and when iOS says the time is up — and
/// an identifier ended twice is a crash while one never ended is the app
/// being killed for it.
final class BackgroundTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private let lock = NSLock()

    /// `expiring` runs on the main thread when iOS is about to take the time
    /// back. Whatever it does, the task is ended straight after.
    init(named name: String, expiring: @escaping () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // Already on the main thread, as UIKit documents.
            expiring()
            self?.end()
        }
    }

    func end() {
        lock.lock()
        let mine = identifier
        identifier = .invalid
        lock.unlock()
        guard mine != .invalid else { return }
        UIApplication.shared.endBackgroundTask(mine)
    }

    deinit {
        end()
    }
}

/// Telling a host its session is over, and meaning it.
///
/// # Why this is not two lines in the view controller
///
/// It used to be: a detached `Task` with `try?` in front of it, started as
/// the screen was dismissed. Three things were wrong with that, and a
/// Windows host demonstrated all three at once — it kept the session, so
/// Sunshine never restored the displays it had changed, and the machine's
/// real monitor stayed off.
///
/// - **It was dropped on the way out.** The task was started as the app was
///   about to be backgrounded or the view torn down, with nothing holding
///   the app awake. A background task does.
/// - **One attempt.** A host that is still shutting the stream down answers
///   a cancel with a refusal, and there was nothing to try again.
/// - **Nobody read the answer.** `try?` throws away the one thing that says
///   whether the session is actually closed.
///
/// It owns itself while it works — the task holds the only reference — so
/// the screen that started it can be dismissed and gone.
final class SessionCloser {
    /// How many times to ask.
    ///
    /// Three, and the reason is the second one rather than the third: a
    /// cancel that arrives while the host is still tearing the stream down
    /// is refused, and a second ask a moment later is the one that works.
    private static let tries = 3
    /// How long to leave between them. Short, because this is usually
    /// happening inside borrowed background time.
    private static let gap: TimeInterval = 1.5

    private let target: StreamTarget
    private let settings: StreamSettings
    private let dusk: Dusk
    private let machine: String
    private let notice: ((String) -> Void)?

    init(
        target: StreamTarget, settings: StreamSettings, dusk: Dusk, machine: String,
        notice: ((String) -> Void)?
    ) {
        self.target = target
        self.settings = settings
        self.dusk = dusk
        self.machine = machine
        self.notice = notice
    }

    /// Close it, after `settle` says the streaming client has let go.
    ///
    /// The waiting matters: `LiStopConnection` runs on a queue of its own,
    /// so a cancel sent the instant the view is dismissed reaches a host
    /// that still has a client attached to the session it is being asked to
    /// close — which is one of the ways a host answers a cancel with a
    /// refusal.
    func close(after settle: @escaping () async -> Void) {
        let keepAwake = BackgroundTask(named: "Dusk close session", expiring: {})
        Task.detached(priority: .userInitiated) { [self] in
            await settle()

            var lastFailure: Error?
            for attempt in 0..<Self.tries {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(Self.gap * 1_000_000_000))
                }
                do {
                    _ = try await dusk.cancelStream(target, settings)
                    lastFailure = nil
                    break
                } catch {
                    lastFailure = error
                }
            }

            let failed = lastFailure != nil
            let name = machine
            let notice = notice
            await MainActor.run {
                // Said on the grid, because by now the stream screen is
                // gone and this is the only place left to say it. Which
                // machine may still be holding a session is something a
                // person can act on; the error behind it is not.
                if failed { notice?(SessionGrace.couldNotClose(machine: name)) }
            }
            keepAwake.end()
        }
    }

    /// Close it now, on the way out of the process.
    ///
    /// Blocking, and deliberately: `applicationWillTerminate` is the last
    /// moment there is, and a detached task started here would be killed
    /// with everything else. iOS allows a few seconds; this takes at most
    /// `limit` of them and then gives up rather than being killed for
    /// overrunning.
    func closeBeforeTheAppGoes(limit: TimeInterval = 2.5) {
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { [self] in
            _ = try? await dusk.cancelStream(target, settings)
            done.signal()
        }
        _ = done.wait(timeout: .now() + limit)
    }
}

/// A block that runs once however many times it is asked to.
///
/// For a wait that can end two ways — the thing happening, or the clock
/// running out — where resuming a continuation twice is a crash.
final class Once {
    private var done = false
    private let lock = NSLock()

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}
