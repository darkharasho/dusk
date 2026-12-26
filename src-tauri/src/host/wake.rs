//! Turning a Mac's screen on before a stream from it starts, and waiting
//! just long enough to be sure it is on.
//!
//! A client asks [`crate::peer::Message::Display`] about a second before it
//! sends the host's `/launch`, and answering that question is what wakes a
//! Mac. The launch is what hangs: the host serves it on its one HTTPS
//! thread and probes its encoder there, which waits on the capture's first
//! frame. Measured on a Mac (see [`crate::host::watchdog`] for the stack),
//! a frame that never comes takes pairing, launch and quit down with it.
//!
//! So the answer is held back until the screen is plainly awake. The whole
//! wait has to fit inside what the asking client allows — two seconds for
//! the reply in every released Dusk ([`crate::peer::display_size_at`]) — so
//! the budget here is well under that, and a screen already awake waits for
//! nothing at all.
//!
//! This is a narrowing, not a cure: one of the three hangs in this Mac's
//! logs happened with the screen awake for two and a half minutes. The
//! recovery in [`crate::host::watchdog`] is what covers the rest.
#![cfg_attr(not(target_os = "macos"), allow(dead_code))]

use std::time::Duration;

/// The most the whole wait may take. The client gives the reply two
/// seconds, and the host still has to measure its screens and write the
/// answer, so this leaves room for both and for the trip back.
pub const BUDGET: Duration = Duration::from_millis(1200);

/// Between looks at the screen's power state. Short: the point is to answer
/// the moment it is awake, not on some tick.
pub const POLL: Duration = Duration::from_millis(50);

/// What the gate does next.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Step {
    /// Answer now.
    Answer,
    /// Look at the screen again in this long.
    Look(Duration),
    /// The screen is awake but was not: give it this long to settle, then
    /// answer.
    Settle(Duration),
}

/// What to do, given the screen's state now, whether it has been found
/// asleep at any point, and how long the gate has already waited.
///
/// Kept pure so the budget is a test rather than a stopwatch.
pub fn step(asleep: bool, found_asleep: bool, waited: Duration) -> Step {
    if asleep {
        // Another look only if it fits inside the budget. Out of budget,
        // the answer goes anyway: a client left waiting reports the host as
        // gone, which is worse than a stream that may start black.
        return match waited.checked_add(POLL) {
            Some(next) if next <= BUDGET => Step::Look(POLL),
            _ => Step::Answer,
        };
    }
    if !found_asleep {
        // The ordinary case, and the one that must cost nothing.
        return Step::Answer;
    }
    // Awake, but it was asleep a moment ago. The display's own power state
    // flips before the capture stack can serve a frame, so what is left of
    // the budget is spent here rather than given back.
    match BUDGET.checked_sub(waited) {
        Some(left) if !left.is_zero() => Step::Settle(left),
        _ => Step::Answer,
    }
}

/// Whether the main screen is asleep right now. `None` where there is no
/// way to ask, which is everywhere but macOS.
pub fn screen_asleep() -> Option<bool> {
    #[cfg(target_os = "macos")]
    {
        // CoreGraphics, declared rather than pulled in as a crate: two
        // functions, both of which have been in the framework since before
        // Dusk existed. Verified on macOS 27.2: a screen idle-slept for
        // hours reads asleep = 1.
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGMainDisplayID() -> u32;
            fn CGDisplayIsAsleep(display: u32) -> u32;
        }
        // Safety: both take or return plain integers and touch nothing of
        // ours. Asking about a display id that has gone is answered, not a
        // crash.
        Some(unsafe { CGDisplayIsAsleep(CGMainDisplayID()) != 0 })
    }
    #[cfg(not(target_os = "macos"))]
    {
        None
    }
}

/// How the wait went, for the log and for nothing else.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Woke {
    /// Nothing to wake, or nothing that can be asked.
    AlreadyAwake,
    /// It was asleep and is awake now.
    Woken,
    /// It was asleep and still was when the budget ran out.
    StillAsleep,
}

/// Wait, within [`BUDGET`], for the main screen to be awake.
///
/// Returns at once on a screen that is already awake, and on every platform
/// that cannot be asked.
pub async fn wait_until_awake() -> Woke {
    wait_until(screen_asleep).await
}

/// The wait itself, over whatever answers "is it asleep?". Taking the
/// question as an argument is what lets the budget be tested without a real
/// screen to put to sleep.
async fn wait_until(mut asleep_now: impl FnMut() -> Option<bool>) -> Woke {
    let started = tokio::time::Instant::now();
    let mut found_asleep = false;
    loop {
        let Some(asleep) = asleep_now() else {
            return Woke::AlreadyAwake;
        };
        found_asleep |= asleep;
        match step(asleep, found_asleep, started.elapsed()) {
            Step::Answer if asleep => return Woke::StillAsleep,
            Step::Answer => {
                return if found_asleep {
                    Woke::Woken
                } else {
                    Woke::AlreadyAwake
                }
            }
            Step::Look(wait) => tokio::time::sleep(wait).await,
            Step::Settle(wait) => {
                tokio::time::sleep(wait).await;
                return Woke::Woken;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_screen_already_awake_waits_for_nothing() {
        assert_eq!(step(false, false, Duration::ZERO), Step::Answer);
    }

    #[test]
    fn a_sleeping_screen_is_looked_at_again_until_the_budget_is_gone() {
        assert_eq!(step(true, true, Duration::ZERO), Step::Look(POLL));
        assert_eq!(step(true, true, BUDGET - POLL), Step::Look(POLL));
        // One poll past the budget is a poll too far.
        assert_eq!(step(true, true, BUDGET), Step::Answer);
        assert_eq!(step(true, true, BUDGET * 2), Step::Answer);
    }

    #[test]
    fn a_screen_that_has_just_woken_settles_for_what_is_left_of_the_budget() {
        assert_eq!(
            step(false, true, Duration::from_millis(200)),
            Step::Settle(Duration::from_millis(1000))
        );
        assert_eq!(step(false, true, BUDGET), Step::Answer);
    }

    #[test]
    fn the_whole_wait_fits_inside_what_the_asking_client_allows() {
        // `peer::display_size_at` gives the reply two seconds, in this Dusk
        // and in every released one. The host also has to measure its
        // screens and the answer has to travel, so the budget must leave
        // real room under that, not shave it.
        let client_allows = Duration::from_secs(2);
        assert!(
            BUDGET * 3 / 2 < client_allows,
            "a bounded wait is no use if the client has already given up"
        );
    }

    #[tokio::test(start_paused = true)]
    async fn an_awake_screen_adds_no_delay_at_all() {
        // Paused time: anything slept here would show up as elapsed.
        let started = tokio::time::Instant::now();
        assert_eq!(wait_until(|| Some(false)).await, Woke::AlreadyAwake);
        assert_eq!(started.elapsed(), Duration::ZERO);
    }

    #[tokio::test(start_paused = true)]
    async fn a_platform_with_no_way_to_ask_waits_for_nothing() {
        let started = tokio::time::Instant::now();
        assert_eq!(wait_until(|| None).await, Woke::AlreadyAwake);
        assert_eq!(started.elapsed(), Duration::ZERO);
    }

    #[tokio::test(start_paused = true)]
    async fn a_screen_that_wakes_part_way_through_is_waited_for_and_no_longer() {
        let mut looks = 0;
        let started = tokio::time::Instant::now();
        // Asleep for the first three looks, awake after.
        let woke = wait_until(|| {
            looks += 1;
            Some(looks <= 3)
        })
        .await;
        assert_eq!(woke, Woke::Woken);
        assert_eq!(started.elapsed(), BUDGET, "the rest of the budget settles");
    }

    #[tokio::test(start_paused = true)]
    async fn a_screen_that_never_wakes_gives_up_on_the_budget_and_answers() {
        let started = tokio::time::Instant::now();
        assert_eq!(wait_until(|| Some(true)).await, Woke::StillAsleep);
        assert!(
            started.elapsed() <= BUDGET,
            "{:?} is past the budget",
            started.elapsed()
        );
    }
}
