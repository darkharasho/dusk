//! Restart a host whose pairing port has died under it.
//!
//! Sunshine serves pairing, launch, resume and quit from one HTTPS thread.
//! When a launch or resume blocks in there — seen on a Mac asked to start a
//! stream with its screen asleep — that thread never comes back: the plain
//! port keeps answering, the web port keeps answering, and every handshake
//! on the pairing port is reset. From outside the machine reads as up and
//! busy, every client sits on "checking whether this machine is paired",
//! and nothing a client can send gets through, since quitting the session
//! goes through the same dead port. It stayed that way for a day.
//!
//! Only the host can mend it, and only by restarting: Sunshine's own restart
//! request is served by the thread that is stuck. So Dusk on the host
//! watches its own pairing port and, once it has plainly died, stops and
//! starts the service.
//!
//! # What blocks, exactly
//!
//! From this Mac's own crash report of 2026-12-25 23:38, the stuck thread
//! is `nvhttp::47984` and its stack is
//!
//! ```text
//! semaphore_wait_trap → _dispatch_semaphore_wait_slow
//!   → video::validate_config → video::validate_encoder
//!   → video::probe_encoders  → nvhttp::launch
//! ```
//!
//! so the probe runs *inside* the launch request, on the one thread that
//! serves pairing, launch, resume and quit, and waits on a capture frame
//! that never arrives. The host's own log stops mid-probe and says nothing
//! more until Dusk stops it ninety seconds later.
//!
//! # Looking closely when a launch is coming
//!
//! A tick of thirty seconds and three strikes is ninety seconds of a host
//! nobody can reach, and the only moment this has ever been seen is the
//! launch that follows a client's display question. That question is also
//! the one warning the host gets, so a Mac that is asked it watches its own
//! pairing port every few seconds for the next minute and restarts in about
//! half a minute rather than a minute and a half.
//!
//! It is armed by *every* display question on a Mac, not only by one that
//! had to wake the screen. Of the three hangs in this machine's logs, two
//! followed a wake by one and six seconds, and the third had the screen
//! awake for two and a half minutes — so a screen that was already on is no
//! promise that the launch will come back.
//!
//! Nothing that is merely slow is restarted: the window is longer than any
//! probe that has ever finished here (the slowest took 13.4 seconds, of
//! which 12.4 were the very wait that hangs; probes inside a launch
//! finished in about half a second).
//! Nor is a host with a client connected: during every stream in these logs
//! the pairing port went on answering, which reads as [`Seen::Fine`] and
//! clears the count. The restart itself keeps the same cooldown, so arming
//! the close watch cannot make a wedged host restart in a loop.

use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use tokio::sync::Notify;

use crate::model::{HostStatus, DEFAULT_HTTPS_PORT, DEFAULT_HTTP_PORT};
use crate::serverinfo::{self, QueryError};
use crate::state::AppState;

/// Between looks. Each is two requests on the loopback, and the cost of
/// looking slowly is that a stuck host stays stuck that much longer.
const TICK: Duration = Duration::from_secs(30);

/// Looks in a row on which the plain port answered and the pairing port did
/// not, before the host is restarted. A host aborts the odd handshake, and
/// a tick is ninety seconds of nobody able to reach it; a stream that was
/// live would have been launched through the very port that is not
/// answering, so there is nothing to protect by waiting longer.
const STRIKES: u8 = 3;

/// Between restarts. A host that comes back wedged is not fixed by being
/// restarted every ninety seconds, and someone may be looking at it.
const COOLDOWN: Duration = Duration::from_secs(10 * 60);

/// Between looks while a launch is expected. Each is still two loopback
/// requests, so it is cheap, and it only runs for [`CLOSE_WATCH_FOR`].
const CLOSE_TICK: Duration = Duration::from_secs(3);

/// How long the pairing port must have been dead, while a launch is
/// expected, before the host is restarted.
///
/// Longer than any probe that has finished on this Mac. The slowest
/// measured stalled 12.4 seconds in the same `validate_config` wait that
/// hangs — the frame arrived in the end — and that was at startup, half a
/// minute after the screen came on; the probes inside a launch finished in
/// about half a second. So this leaves a dozen seconds beyond the worst
/// near-miss, and anything slower than that is indistinguishable from the
/// hang it is being told apart from.
const CLOSE_WINDOW: Duration = Duration::from_secs(25);

/// How long a display question keeps the close watch armed. The launch
/// arrives about a second later and the hang shows itself within a few, so
/// this only has to outlast one launch attempt and a client's retry.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
const CLOSE_WATCH_FOR: Duration = Duration::from_secs(75);

/// How long the pairing port must have been dead before a restart, for the
/// cadence being watched at.
const fn window(watch: Watch) -> Duration {
    match watch {
        // The first dead look starts the clock, so the third falls exactly
        // on it: ninety seconds of looking, as before.
        Watch::Normal => Duration::from_secs(TICK.as_secs() * (STRIKES as u64 - 1)),
        Watch::Close => CLOSE_WINDOW,
    }
}

/// How closely the port is being watched.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Watch {
    Normal,
    /// A launch is expected: a client asked this machine's display question
    /// moments ago.
    Close,
}

/// What one look at the host's own ports showed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Seen {
    /// Both ports answered, or the plain one did not: nothing is wedged,
    /// or nothing is running to be wedged.
    Fine,
    /// The plain port answered and the pairing port completed no handshake.
    PairingPortDead,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Wait,
    Restart,
}

/// The decision, kept apart from the looking so it can be tested.
///
/// How long the port has been dead, rather than how many looks have found
/// it dead, because the two cadences would otherwise mean two counts and a
/// strike taken at one cadence would be worth three times a strike taken at
/// the other.
#[derive(Debug, Default)]
pub struct Watchdog {
    dead_since: Option<Instant>,
    restarted_at: Option<Instant>,
}

impl Watchdog {
    pub fn observe(&mut self, seen: Seen, watch: Watch, now: Instant) -> Verdict {
        match seen {
            Seen::Fine => {
                self.dead_since = None;
                Verdict::Wait
            }
            Seen::PairingPortDead => {
                let dead_since = *self.dead_since.get_or_insert(now);
                if now.saturating_duration_since(dead_since) < window(watch) {
                    return Verdict::Wait;
                }
                let cooling = self
                    .restarted_at
                    .is_some_and(|at| now.saturating_duration_since(at) < COOLDOWN);
                if cooling {
                    return Verdict::Wait;
                }
                self.dead_since = None;
                self.restarted_at = Some(now);
                Verdict::Restart
            }
        }
    }

    /// How long the pairing port has been dead, for the log.
    fn dead_for(&self, now: Instant) -> Duration {
        self.dead_since
            .map_or(Duration::ZERO, |at| now.saturating_duration_since(at))
    }
}

/// When the close watch, if armed, runs out. Shared because the thing that
/// arms it is a peer request and the thing that reads it is the loop below.
static CLOSE_WATCH_UNTIL: Mutex<Option<Instant>> = Mutex::new(None);

/// Wakes the loop when the close watch is armed, so arming takes effect
/// now rather than at the end of a thirty-second sleep.
fn armed() -> &'static Notify {
    static ARMED: OnceLock<Notify> = OnceLock::new();
    ARMED.get_or_init(Notify::new)
}

/// Watch this machine's pairing port closely for the next little while: a
/// client has asked the display question, so a launch is on its way.
///
/// Does nothing off macOS, which has never been seen to wedge this way and
/// whose behaviour is deliberately left alone.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn watch_closely() {
    if !cfg!(target_os = "macos") {
        return;
    }
    arm_at(Instant::now());
    armed().notify_one();
}

#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn arm_at(now: Instant) {
    let until = now + CLOSE_WATCH_FOR;
    let mut guard = CLOSE_WATCH_UNTIL.lock().unwrap_or_else(|e| e.into_inner());
    // A second question while one is already armed extends the watch rather
    // than cutting it short.
    let longer = match *guard {
        Some(at) => at < until,
        None => true,
    };
    if longer {
        *guard = Some(until);
    }
}

/// How closely to watch right now, forgetting a watch that has run out.
fn watch_at(now: Instant) -> Watch {
    let mut guard = CLOSE_WATCH_UNTIL.lock().unwrap_or_else(|e| e.into_inner());
    match *guard {
        Some(until) if until > now => Watch::Close,
        Some(_) => {
            *guard = None;
            Watch::Normal
        }
        None => Watch::Normal,
    }
}

pub fn spawn(state: Arc<AppState>) {
    tauri::async_runtime::spawn(async move {
        let Some(tls) = crate::state::loopback_tls_client() else {
            eprintln!("dusk: cannot watch hosting's pairing port: no TLS client");
            return;
        };
        let mut watchdog = Watchdog::default();
        loop {
            let tick = match watch_at(Instant::now()) {
                Watch::Normal => TICK,
                Watch::Close => CLOSE_TICK,
            };
            // Either the tick runs out or a display question arms the close
            // watch, in which case the next look comes at the close cadence
            // instead of at the end of a long sleep.
            tokio::select! {
                _ = tokio::time::sleep(tick) => {}
                _ = armed().notified() => {}
            }
            let seen = look(&state.http, &tls).await;
            let now = Instant::now();
            let dead_for = watchdog.dead_for(now);
            if watchdog.observe(seen, watch_at(now), now) == Verdict::Restart {
                restart(&state, dead_for).await;
            }
        }
    });
}

/// One look at both ports on the loopback.
///
/// The pairing port is asked with a certificate it has never seen, which a
/// healthy host answers with its "not authorized" document: any answer at
/// all means the thread behind it is alive. Only no answer — a reset, a
/// handshake that never completes, a timeout — counts.
async fn look(http: &reqwest::Client, tls: &reqwest::Client) -> Seen {
    if serverinfo::query_http(http, "127.0.0.1", DEFAULT_HTTP_PORT)
        .await
        .is_err()
    {
        return Seen::Fine;
    }
    match serverinfo::query_https(tls, "127.0.0.1", DEFAULT_HTTPS_PORT).await {
        Err(QueryError::Unreachable(_)) => Seen::PairingPortDead,
        Ok(_) | Err(QueryError::Answered(_)) => Seen::Fine,
    }
}

/// Stop and start the service, rather than ask the host to restart itself:
/// the thread that would serve that request is the one that is stuck.
async fn restart(state: &AppState, dead_for: Duration) {
    // Something answering on the hosting ports that Dusk is not running is
    // not Dusk's to restart.
    if !matches!(
        state.host.probe().await,
        Ok(HostStatus::Installed { running: true, .. })
    ) {
        eprintln!(
            "dusk: hosting's pairing port is not answering, but hosting is not running under Dusk here, so it is left alone"
        );
        return;
    }
    eprintln!(
        "dusk: hosting answers on its plain port but its pairing port has completed no handshake for {}s; restarting hosting",
        dead_for.as_secs()
    );
    if let Err(err) = state.host.stop().await {
        // Worth going on to the start: a stop that reported a failure may
        // still have taken the process down.
        eprintln!("dusk: stopping hosting to restart it: {err}");
    }
    match state.host.start().await {
        Ok(()) => {
            eprintln!("dusk: hosting restarted");
            state.request_refresh();
        }
        Err(err) => eprintln!("dusk: could not start hosting again: {err}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pairing_port_dead_for_three_looks_restarts_the_host_and_one_look_does_not() {
        let mut dog = Watchdog::default();
        let start = Instant::now();
        let at = |n: u64| start + TICK * n as u32;
        let mut look = |n| dog.observe(Seen::PairingPortDead, Watch::Normal, at(n));
        assert_eq!(look(0), Verdict::Wait);
        assert_eq!(look(1), Verdict::Wait);
        assert_eq!(look(2), Verdict::Restart);
    }

    #[test]
    fn one_answered_handshake_starts_the_count_over() {
        let mut dog = Watchdog::default();
        let start = Instant::now();
        let at = |n: u64| start + TICK * n as u32;
        let dead = Seen::PairingPortDead;
        assert_eq!(dog.observe(dead, Watch::Normal, at(0)), Verdict::Wait);
        assert_eq!(dog.observe(dead, Watch::Normal, at(1)), Verdict::Wait);
        assert_eq!(dog.observe(Seen::Fine, Watch::Normal, at(2)), Verdict::Wait);
        assert_eq!(dog.observe(dead, Watch::Normal, at(3)), Verdict::Wait);
        assert_eq!(dog.observe(dead, Watch::Normal, at(4)), Verdict::Wait);
        assert_eq!(dog.observe(dead, Watch::Normal, at(5)), Verdict::Restart);
    }

    #[test]
    fn a_host_that_comes_back_wedged_is_not_restarted_again_for_ten_minutes() {
        let mut dog = Watchdog::default();
        let start = Instant::now();
        for n in 0..STRIKES {
            dog.observe(
                Seen::PairingPortDead,
                Watch::Normal,
                start + TICK * u32::from(n),
            );
        }
        // Still dead on every look after: the time adds up again, but the
        // restart waits for the cooldown.
        let mut verdicts = Vec::new();
        for n in u32::from(STRIKES)..=((COOLDOWN.as_secs() / TICK.as_secs()) as u32 * 2) {
            verdicts.push(dog.observe(Seen::PairingPortDead, Watch::Normal, start + TICK * n));
        }
        let restarts = verdicts.iter().filter(|v| **v == Verdict::Restart).count();
        assert_eq!(restarts, 1, "{verdicts:?}");
    }

    #[test]
    fn a_launch_that_wedges_the_port_is_mended_in_half_a_minute_rather_than_a_minute_and_a_half() {
        let mut dog = Watchdog::default();
        let start = Instant::now();
        let mut restarted_after = None;
        for n in 0.. {
            let now = start + CLOSE_TICK * n;
            if dog.observe(Seen::PairingPortDead, Watch::Close, now) == Verdict::Restart {
                restarted_after = Some(now.saturating_duration_since(start));
                break;
            }
            assert!(n < 100, "the close watch never restarted");
        }
        let after = restarted_after.unwrap();
        assert!(
            after >= CLOSE_WINDOW && after < CLOSE_WINDOW + CLOSE_TICK,
            "restarted after {after:?}"
        );
        assert!(after < window(Watch::Normal), "no faster than before");
    }

    #[test]
    fn a_launch_that_is_only_slow_is_left_alone() {
        // Measured on this Mac: the slowest probe that ever finished stalled
        // 12.4 seconds in the same wait that hangs, and the ones inside a
        // launch took about half a second. A port that comes back inside
        // that is a host that was busy, not wedged.
        let slowest_probe_that_finished = Duration::from_millis(12_400);
        let mut dog = Watchdog::default();
        let start = Instant::now();
        for n in 0.. {
            let now = start + CLOSE_TICK * n;
            if now.saturating_duration_since(start) > slowest_probe_that_finished {
                break;
            }
            assert_eq!(
                dog.observe(Seen::PairingPortDead, Watch::Close, now),
                Verdict::Wait,
                "restarted a launch that was only slow, {n} looks in"
            );
        }
    }

    #[test]
    fn a_port_that_answers_again_clears_the_close_watch_count_too() {
        let mut dog = Watchdog::default();
        let start = Instant::now();
        let dead = Seen::PairingPortDead;
        for n in 0..5 {
            assert_eq!(
                dog.observe(dead, Watch::Close, start + CLOSE_TICK * n),
                Verdict::Wait
            );
        }
        assert_eq!(
            dog.observe(Seen::Fine, Watch::Close, start + CLOSE_TICK * 5),
            Verdict::Wait
        );
        // The stream started after all; the window begins again from here.
        assert_eq!(
            dog.observe(dead, Watch::Close, start + CLOSE_TICK * 6 + CLOSE_WINDOW),
            Verdict::Wait
        );
    }

    #[test]
    fn the_close_watch_shares_the_cooldown_so_it_cannot_restart_in_a_loop() {
        let mut dog = Watchdog::default();
        let start = Instant::now();
        let mut restarts = 0;
        // A whole cooldown's worth of looks at the close cadence, on a host
        // that stays wedged.
        for n in 0..=((COOLDOWN.as_secs() / CLOSE_TICK.as_secs()) as u32) {
            if dog.observe(Seen::PairingPortDead, Watch::Close, start + CLOSE_TICK * n)
                == Verdict::Restart
            {
                restarts += 1;
            }
        }
        assert_eq!(restarts, 1);
    }

    #[test]
    fn a_display_question_arms_the_close_watch_and_it_runs_out_on_its_own() {
        let start = Instant::now();
        assert_eq!(watch_at(start), Watch::Normal);
        arm_at(start);
        assert_eq!(watch_at(start + CLOSE_TICK), Watch::Close);
        assert_eq!(watch_at(start + CLOSE_WATCH_FOR), Watch::Normal);
        // A second question while one is armed extends it rather than
        // cutting it short.
        arm_at(start);
        arm_at(start + Duration::from_secs(1));
        assert_eq!(watch_at(start + CLOSE_WATCH_FOR), Watch::Close);
        assert_eq!(watch_at(start + CLOSE_WATCH_FOR * 2), Watch::Normal);
    }
}
