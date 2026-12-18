//! Driving `kscreen-doctor`.
//!
//! Split from [`super::virtual_output`] on two counts. It is a driver rather
//! than a policy — process invocation and text, nothing about modules or
//! Sunshine — and it has no crate dependencies at all, which is what lets it
//! be compiled and run against a real KDE box without the rest of Dusk.
//! Every call below was checked that way rather than reasoned about, as
//! `pointer_watch_kwin`'s were.
//!
//! Three things cost a round trip each:
//!
//! - **Colour codes go into a pipe.** `^Output` matches nothing until they
//!   are stripped.
//! - **A custom mode has its own grammar.** Every other setting is
//!   `WIDTHxHEIGHT@RATE`; this one is `width.height.rate-in-mHz.blanking`,
//!   dot-separated. Its own `--help` aborts silently unless Qt is handed
//!   `QT_QPA_PLATFORM=offscreen`.
//! - **A mode cannot be chosen by size.** Added as 2384x1668 and reported at
//!   `@59.96`, it answers "not found" to `mode.2384x1668`, works for
//!   `mode.2384x1668@60`, and will not parse `mode.2384x1668@59.96`. So
//!   [`Mode`] carries an id and switching uses it.
//!
//! It also **exits 0 when it refuses**, printing the refusal to stdout, so
//! the exit status is not what tells you a call did nothing.

// Compiled everywhere and called only on Linux, as `screen_mode` is: this is
// text handling, and its tests are worth running wherever the work is being
// done rather than only in CI.
#![cfg_attr(not(target_os = "linux"), allow(dead_code))]

use std::process::Command;

/// The output a freshly loaded `vkms` presents. KWin names it after the
/// connector, and vkms only ever makes one.
pub const OUTPUT_NAME: &str = "Virtual-1";

/// Refresh rate for a mode added for a client, in mHz as `kscreen-doctor`
/// takes it. 60Hz because a desktop being read is not a game, and a rate the
/// compositor has to software-composite is the cost worth not doubling.
const RATE_MHZ: u32 = 60_000;

/// A mode, with the id `kscreen-doctor` knows it by.
///
/// The id is what switching uses. `mode.<width>x<height>` does not work —
/// the mode is reported at `@59.96` and `mode.2384x1668` answers "not
/// found", while `mode.2384x1668@60` works and `mode.2384x1668@59.96` will
/// not even parse. The id sidesteps all of that.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Mode {
    pub id: u32,
    pub size: (u32, u32),
}

/// One output, as `kscreen-doctor -o` describes it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Output {
    /// The id `kscreen-doctor` wants for every setting. Not stable across
    /// runs — an output appearing renumbers the rest — so it is read fresh
    /// each time rather than remembered.
    pub id: u32,
    pub name: String,
    pub enabled: bool,
    /// Modes it will show, in the order listed.
    pub modes: Vec<Mode>,
    /// The size it is showing now.
    pub current: Option<(u32, u32)>,
    /// The connector's own preferred mode, marked `!`.
    ///
    /// Needed because a custom mode cannot be removed while the output is
    /// *using* one, and because custom modes are **prepended** — the first
    /// listed mode is not the hardware's, it is the most recently added
    /// custom one. Both found the hard way.
    pub preferred: Option<Mode>,
    /// How many custom modes are on it, which is what `removeCustomMode`
    /// indexes into.
    pub custom_modes: usize,
}

/// Parse `kscreen-doctor -o`.
///
/// Colour codes are stripped first: `kscreen-doctor` writes them even into a
/// pipe, so `^Output` matches nothing without this — a half hour went into
/// that once already.
pub fn parse_outputs(text: &str) -> Vec<Output> {
    let plain = strip_ansi(text);
    let mut outputs: Vec<Output> = Vec::new();
    // Custom modes are listed on the lines *after* their heading, so the
    // parser has to stay in that state across lines.
    let mut in_custom_modes = false;

    for line in plain.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("Output: ") {
            in_custom_modes = false;
            let mut parts = rest.split_whitespace();
            let Some(id) = parts.next().and_then(|id| id.parse().ok()) else {
                continue;
            };
            let Some(name) = parts.next() else { continue };
            outputs.push(Output {
                id,
                name: name.to_string(),
                enabled: false,
                modes: Vec::new(),
                current: None,
                preferred: None,
                custom_modes: 0,
            });
            continue;
        }
        let Some(output) = outputs.last_mut() else {
            continue;
        };
        if trimmed == "enabled" {
            output.enabled = true;
        } else if let Some(modes) = trimmed.strip_prefix("Modes:") {
            let (listed, current, preferred) = parse_modes(modes);
            output.modes = listed;
            output.current = current;
            output.preferred = preferred;
        } else if let Some(rest) = trimmed.strip_prefix("Custom modes:") {
            // `None` on the same line when there are none; otherwise the
            // line is bare and the modes follow it, indented, one per line
            // and numbered. Counting what is on this line found zero every
            // time and so removed nothing — they accumulated, one per
            // client that ever connected, until a live run showed three
            // identical modes on one output.
            output.custom_modes = 0;
            in_custom_modes = rest.trim() != "None";
        } else if in_custom_modes {
            // `<index>: <width>x<height>@<rate>`. Anything else ends the
            // list — `Geometry:` is the next key in practice, but keying off
            // the shape rather than the successor keeps this from breaking
            // when a field is added between them.
            if is_custom_mode_line(trimmed) {
                output.custom_modes += 1;
            } else {
                in_custom_modes = false;
            }
        }
    }
    outputs
}

/// Whether a line is one of the numbered custom-mode entries.
///
/// `0: 2384x1668@59.96`. The index matters as well as the shape: it is what
/// `removeCustomMode` takes.
fn is_custom_mode_line(line: &str) -> bool {
    let Some((index, rest)) = line.split_once(':') else {
        return false;
    };
    index.trim().parse::<u32>().is_ok()
        && rest
            .trim()
            .split('@')
            .next()
            .and_then(|size| size.split_once('x'))
            .is_some_and(|(w, h)| {
                w.trim().parse::<u32>().is_ok() && h.trim().parse::<u32>().is_ok()
            })
}

/// The sizes in a `Modes:` line, and which one is current.
///
/// Each entry is `<id>:<width>x<height>@<rate>`, with `*` marking the
/// current mode and `!` the preferred one.
fn parse_modes(line: &str) -> (Vec<Mode>, Option<(u32, u32)>, Option<Mode>) {
    let mut modes: Vec<Mode> = Vec::new();
    let mut current = None;
    let mut preferred = None;
    for entry in line.split_whitespace() {
        let Some((id, rest)) = entry.split_once(':') else {
            continue;
        };
        let Ok(id) = id.parse::<u32>() else { continue };
        let is_current = rest.contains('*');
        let is_preferred = rest.contains('!');
        let size = rest
            .split('@')
            .next()
            .and_then(|size| size.split_once('x'))
            .and_then(|(w, h)| Some((w.parse().ok()?, h.trim().parse().ok()?)));
        if let Some(size) = size {
            if is_current {
                current = Some(size);
            }
            if is_preferred {
                preferred = Some(Mode { id, size });
            }
            // The same size appears at several rates; the first is enough,
            // and keeping all of them would make `offer` pick arbitrarily.
            if !modes.iter().any(|m| m.size == size) {
                modes.push(Mode { id, size });
            }
        }
    }
    (modes, current, preferred)
}

/// Drop the colour codes `kscreen-doctor` writes even into a pipe.
fn strip_ansi(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        if c != '\u{1b}' {
            out.push(c);
            continue;
        }
        // CSI ... final byte in @-~. Anything else is left as it is rather
        // than guessed at.
        if chars.next() != Some('[') {
            continue;
        }
        for c in chars.by_ref() {
            if ('@'..='~').contains(&c) {
                break;
            }
        }
    }
    out
}

/// The size to ask `kscreen-doctor` for, given what the client wants.
///
/// Returns what was asked for; the compositor snaps it to a multiple of 8
/// and the result is within `best_mode`'s tolerance, so there is nothing to
/// correct for here. Separated out because the *rounding* is the part worth
/// a test — a caller that pre-rounded would be rounding twice.
pub fn custom_mode_argument(want: (u32, u32)) -> String {
    format!("{}.{}.{}.reduced", want.0.max(1), want.1.max(1), RATE_MHZ)
}

/// Run `kscreen-doctor`, with the environment it needs.
///
/// `WAYLAND_DISPLAY` is defaulted for the same reason `screen_mode` defaults
/// `DISPLAY`: Sunshine's prep commands inherit its environment, and a host
/// started as a service may carry no session at all. `QT_QPA_PLATFORM` is
/// not set here — `offscreen` is only needed for `--help`, and setting it
/// for a real call makes kscreen-doctor talk to nothing.
fn kscreen(args: &[&str]) -> Result<String, String> {
    let mut command = Command::new("kscreen-doctor");
    command.args(args);
    if std::env::var_os("WAYLAND_DISPLAY").is_none() {
        command.env("WAYLAND_DISPLAY", "wayland-1");
    }
    if std::env::var_os("XDG_RUNTIME_DIR").is_none() {
        // The user bus lives here, and without it kscreen-doctor finds no
        // compositor to ask.
        if let Some(uid) = own_uid() {
            command.env("XDG_RUNTIME_DIR", format!("/run/user/{uid}"));
        }
    }
    let output = command
        .output()
        .map_err(|e| format!("kscreen-doctor could not be run: {e}"))?;
    // It exits 0 even when it refuses, and says so on stdout, so the status
    // is not the thing to check — `Unable to parse arguments` arrives as a
    // successful run that did nothing.
    let text = String::from_utf8_lossy(&output.stdout).into_owned();
    if text.contains("Unable to parse arguments") {
        return Err(format!("kscreen-doctor refused: {}", text.trim()));
    }
    if !output.status.success() {
        return Err(format!(
            "kscreen-doctor failed: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    Ok(text)
}

/// This process's real user id, read rather than asked for.
///
/// `libc::getuid` would do it in one call and is already in the tree, but it
/// is the only crate this file would need — and being dependency-free is
/// what lets it be compiled against a live compositor on its own. The `Uid:`
/// line gives real, effective, saved and filesystem ids; the first is the
/// one `/run/user` is named for.
fn own_uid() -> Option<u32> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    uid_from_status(&status)
}

/// The real uid out of `/proc/self/status`.
fn uid_from_status(status: &str) -> Option<u32> {
    status
        .lines()
        .find_map(|line| line.strip_prefix("Uid:"))?
        .split_whitespace()
        .next()?
        .parse()
        .ok()
}

/// Every output the compositor has right now.
pub fn outputs() -> Result<Vec<Output>, String> {
    Ok(parse_outputs(&kscreen(&["-o"])?))
}

/// The virtual output, if there is one.
pub fn find() -> Result<Option<Output>, String> {
    Ok(outputs()?.into_iter().find(|o| o.name == OUTPUT_NAME))
}

/// Give the virtual output a mode of `want`'s shape and switch to it.
///
/// Returns the size the compositor actually settled on, which is `want`
/// snapped to a multiple of 8.
///
/// Any custom modes already on the output are removed first. They accumulate
/// otherwise — one per client that ever connected — and `removeCustomMode`
/// indexes into the list, so a growing list is also a moving target.
pub fn offer(want: (u32, u32)) -> Result<(u32, u32), String> {
    let output = find()?.ok_or("there is no virtual output to size")?;
    clear_custom_modes(&output)?;

    let id = output.id.to_string();
    let arg = format!("output.{id}.addCustomMode.{}", custom_mode_argument(want));
    kscreen(&[&arg])?;

    // Read back rather than assume: the snapping is the compositor's, and a
    // mode it declined to add would otherwise be switched to silently.
    let after = find()?.ok_or("the virtual output went away while being sized")?;
    let added = after
        .modes
        .iter()
        .copied()
        .find(|m| close_enough(m.size, want))
        .ok_or_else(|| format!("the compositor would not add a {}x{} mode", want.0, want.1))?;

    // By id, not by size: see `Mode`.
    let mode = format!("output.{}.mode.{}", after.id, added.id);
    kscreen(&[&mode])?;
    Ok(added.size)
}

/// Whether a mode the compositor produced is the shape that was asked for.
///
/// Within 1% on each side, which covers the multiple-of-8 snapping — 2388
/// becomes 2384, 0.17% — without accepting a mode of a different shape that
/// happens to be nearby.
fn close_enough(got: (u32, u32), want: (u32, u32)) -> bool {
    let within = |a: u32, b: u32| {
        let (a, b) = (u64::from(a), u64::from(b));
        a.abs_diff(b) * 100 <= a.max(b)
    };
    within(got.0, want.0) && within(got.1, want.1)
}

/// Drop every custom mode on an output.
///
/// Removed from the end, because each removal renumbers the ones after it.
fn clear_custom_modes(output: &Output) -> Result<(), String> {
    for index in (0..output.custom_modes).rev() {
        let arg = format!("output.{}.removeCustomMode.{index}", output.id);
        kscreen(&[&arg])?;
    }
    Ok(())
}

/// Turn the virtual output on, ready to be sized by whoever connects.
pub fn enable_output() -> Result<(), String> {
    let output = find()?.ok_or("the virtual display did not appear")?;
    if !output.enabled {
        kscreen(&[&format!("output.{}.enable", output.id)])?;
    }
    Ok(())
}

/// Park the virtual output: off any custom mode, modes removed, disabled.
///
/// All three, in that order, and the order is not a preference — each step
/// is refused unless the one before it happened:
///
/// - **A custom mode cannot be removed while the output is using one.**
///   `removeCustomMode` exits 0 and does nothing. Five modes, five removals,
///   still five — until the output was moved to a mode the hardware has.
/// - **Nothing applies to a disabled output at all**, mode changes included,
///   so disabling has to come last.
///
/// The mode moved to is the *preferred* one, not the first listed: custom
/// modes are prepended, so after one is added the first entry is the custom
/// mode rather than the connector's own.
pub fn disable_output() -> Result<(), String> {
    let Some(output) = find()? else {
        // Nothing to park. Not an error: the module may never have loaded,
        // or something else may have unloaded it.
        return Ok(());
    };
    if !output.enabled && output.custom_modes == 0 {
        return Ok(());
    }

    // Enabled first, because a disabled output accepts nothing — including
    // the two steps below.
    if !output.enabled {
        kscreen(&[&format!("output.{}.enable", output.id)])?;
    }
    if let Some(preferred) = find()?.and_then(|o| o.preferred) {
        let output = find()?.ok_or("the virtual output went away while being parked")?;
        kscreen(&[&format!("output.{}.mode.{}", output.id, preferred.id)])?;
    }
    // Re-read before each step: nothing here should assume an id twice in a
    // row — see `Output::id`.
    if let Some(output) = find()? {
        clear_custom_modes(&output)?;
    }
    if let Some(output) = find()? {
        if output.enabled {
            kscreen(&[&format!("output.{}.disable", output.id)])?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Real output from `kscreen-doctor -o` on Bazzite, KWin 6.8.4, with
    /// `vkms` loaded: one virtual output and two 3440x1440 monitors. Cut to
    /// output so the stripping is exercised by something real.
    const REAL: &str = "\u{1b}[01;32mOutput: \u{1b}[0;0m1 Virtual-1 b1fa8fad-0a59-4891-b339-ee58aa4418d7
\t\u{1b}[01;32menabled\u{1b}[0;0m
\t\u{1b}[01;32mconnected\u{1b}[0;0m
\t\u{1b}[01;34mModes: \u{1b}[0;0m 1:1024x768@60.00*!  2:4096x2160@60.00  6:1920x1440@60.00  13:1600x1200@60.00  22:1280x960@60.00
\t\u{1b}[01;33mCustom modes:\u{1b}[0;0m None
\t\u{1b}[01;33mGeometry: \u{1b}[0;0m6880,0 1024x768
Output: 2 DP-4 83e7dc9b-4dcb-4f80-b047-f5b37c885587
\tenabled
\tModes:  35:3440x1440@59.96!  37:3440x1440@119.96*  40:2560x1440@59.95
\tCustom modes: None
\tGeometry: 0,0 3440x1440
Output: 3 DP-2 a94b6a9b-fe80-4adb-ab9f-57763d678995
\tenabled
\tModes:  56:3440x1440@59.96!  58:3440x1440@119.96*  61:2560x1440@59.95
\tCustom modes: None
\tGeometry: 3440,0 3440x1440
";

    /// the lines this parses, with the colour codes left in on the first
    #[test]
    fn the_real_output_parses() {
        let outputs = parse_outputs(REAL);
        assert_eq!(outputs.len(), 3);

        let virt = &outputs[0];
        assert_eq!(virt.id, 1);
        assert_eq!(virt.name, OUTPUT_NAME);
        assert!(virt.enabled);
        assert_eq!(virt.current, Some((1024, 768)));
        assert_eq!(virt.custom_modes, 0);
        // The 4:3 sizes neither Samsung offers, which is the whole point.
        let sizes: Vec<_> = virt.modes.iter().map(|m| m.size).collect();
        assert!(sizes.contains(&(1920, 1440)));
        assert!(sizes.contains(&(1280, 960)));
        // Custom modes are prepended, so the first listed mode is not
        // necessarily the hardware's — the `!` marker is what identifies it.
        assert_eq!(
            virt.preferred,
            Some(Mode {
                id: 1,
                size: (1024, 768)
            })
        );
        // The id is carried, because switching needs it rather than the size.
        assert_eq!(
            virt.modes[0],
            Mode {
                id: 1,
                size: (1024, 768)
            }
        );
        assert_eq!(
            virt.modes
                .iter()
                .find(|m| m.size == (1920, 1440))
                .unwrap()
                .id,
            6
        );

        assert_eq!(outputs[1].name, "DP-4");
        assert_eq!(outputs[1].current, Some((3440, 1440)));
    }

    #[test]
    fn the_current_mode_is_the_starred_one_not_the_preferred_one() {
        let (modes, current, preferred) =
            parse_modes(" 1:3440x1440@59.96!  2:1920x1080@120.00*  3:1280x720@60.00 ");
        assert_eq!(current, Some((1920, 1080)));
        // `!` is the connector's own, and is what parking returns to.
        assert_eq!(
            preferred,
            Some(Mode {
                id: 1,
                size: (3440, 1440)
            })
        );
        assert_eq!(
            modes.iter().map(|m| m.size).collect::<Vec<_>>(),
            vec![(3440, 1440), (1920, 1080), (1280, 720)]
        );
        assert_eq!(
            modes.iter().map(|m| m.id).collect::<Vec<_>>(),
            vec![1, 2, 3]
        );
    }

    #[test]
    fn colour_codes_do_not_hide_an_output() {
        // The failure this prevents: `^Output` matching nothing, because
        // every line begins with an escape sequence.
        assert!(
            parse_outputs("\u{1b}[01;32mOutput: \u{1b}[0;0m7 Virtual-1 abc\n")
                .first()
                .is_some_and(|o| o.id == 7 && o.name == OUTPUT_NAME)
        );
        assert_eq!(strip_ansi("\u{1b}[01;32mplain\u{1b}[0;0m"), "plain");
    }

    #[test]
    fn a_disabled_output_is_read_as_disabled() {
        let text = "Output: 1 Virtual-1 abc\n\tdisabled\n\tModes:  1:1024x768@60.00*\n";
        let outputs = parse_outputs(text);
        assert!(!outputs[0].enabled);
    }

    /// The real format, which is not what it looks like. `None` sits on the
    /// heading line, but actual modes are on the lines *after* it, indented
    /// and numbered. Counting the heading line found zero every time, so
    /// nothing was ever removed and they accumulated — a live run ended up
    /// with three identical modes on one output before this was noticed.
    #[test]
    fn custom_modes_are_counted_from_the_lines_after_their_heading() {
        let none = parse_outputs("Output: 1 Virtual-1 a\n\tCustom modes: None\n");
        assert_eq!(none[0].custom_modes, 0);

        let three = parse_outputs(
            "Output: 1 Virtual-1 a\n\
             \tCustom modes:\n\
             \t\t0: 2384x1668@59.96\n\
             \t\t1: 2384x1668@59.96\n\
             \t\t2: 2552x1179@59.96\n\
             \tGeometry: 6880,0 1024x768\n",
        );
        assert_eq!(three[0].custom_modes, 3);
    }

    /// The list ends at the first line that is not a numbered mode, so a
    /// field appearing after it is not counted as one.
    #[test]
    fn the_custom_mode_list_ends_at_the_next_field() {
        let one = parse_outputs(
            "Output: 1 Virtual-1 a\n\
             \tCustom modes:\n\
             \t\t0: 2384x1668@59.96\n\
             \tGeometry: 6880,0 1024x768\n\
             \tScale: 1\n\
             \tVrr: incapable\n",
        );
        assert_eq!(one[0].custom_modes, 1);
    }

    /// And it does not leak into the next output.
    #[test]
    fn custom_modes_do_not_carry_to_the_next_output() {
        let two = parse_outputs(
            "Output: 1 Virtual-1 a\n\
             \tCustom modes:\n\
             \t\t0: 2384x1668@59.96\n\
             Output: 2 DP-4 b\n\
             \tCustom modes: None\n",
        );
        assert_eq!(two[0].custom_modes, 1);
        assert_eq!(two[1].custom_modes, 0);
    }

    /// After a custom mode is added it is *first* in the list and carries
    /// the `*`, while the connector's own keeps the `!`. Parking has to
    /// return to the latter, so reading the first entry would put the output
    /// back on the very mode being removed — which is refused.
    #[test]
    fn a_prepended_custom_mode_does_not_become_the_preferred_one() {
        let (modes, current, preferred) =
            parse_modes(" 1:2384x1668@59.96*  2:1024x768@60.00!  36:2384x1668@59.96 ");
        assert_eq!(current, Some((2384, 1668)));
        assert_eq!(
            preferred,
            Some(Mode {
                id: 2,
                size: (1024, 768)
            })
        );
        assert_ne!(modes.first().map(|m| m.id), preferred.map(|m| m.id));
    }

    #[test]
    fn a_numbered_mode_line_is_told_from_anything_else() {
        assert!(is_custom_mode_line("0: 2384x1668@59.96"));
        assert!(is_custom_mode_line("12: 1920x1080@60.00"));
        assert!(!is_custom_mode_line("Geometry: 6880,0 1024x768"));
        assert!(!is_custom_mode_line("Scale: 1"));
        assert!(!is_custom_mode_line("Vrr: incapable"));
        assert!(!is_custom_mode_line(""));
    }

    #[test]
    fn nonsense_is_no_outputs_rather_than_a_panic() {
        assert!(parse_outputs("").is_empty());
        assert!(parse_outputs("command not found").is_empty());
        // An id that is not a number is skipped, not guessed at.
        assert!(parse_outputs("Output: eDP-1 something\n").is_empty());
    }

    /// `/proc/self/status` as Linux writes it. Only the first of the four
    /// ids is `/run/user`'s name.
    #[test]
    fn the_real_uid_is_the_first_of_the_four() {
        let status =
            "Name:\tdusk\nState:\tS (sleeping)\nUid:\t1000\t1000\t1000\t1000\nGid:\t1000\n";
        assert_eq!(uid_from_status(status), Some(1000));
        // A setuid process reports a different effective id second; the real
        // one is still what names the runtime directory.
        assert_eq!(uid_from_status("Uid:\t1000\t0\t0\t0\n"), Some(1000));
        assert_eq!(uid_from_status("Gid:\t1000\n"), None);
        assert_eq!(uid_from_status(""), None);
    }

    #[test]
    fn a_custom_mode_argument_is_the_shape_kscreen_doctor_wants() {
        assert_eq!(
            custom_mode_argument((2388, 1668)),
            "2388.1668.60000.reduced"
        );
        assert_eq!(
            custom_mode_argument((2556, 1179)),
            "2556.1179.60000.reduced"
        );
    }

    #[test]
    fn a_zero_sized_request_is_not_sent_as_zero() {
        // Nothing should ask for this, but a mode of 0 would be rejected by
        // the compositor with nothing useful said about why.
        assert_eq!(custom_mode_argument((0, 0)), "1.1.60000.reduced");
    }
}
