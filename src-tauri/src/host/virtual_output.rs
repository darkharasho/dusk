//! A screen of the client's own shape on KDE Wayland.
//!
//! The Wayland answer to [`super::virtual_screen`]'s Windows driver, and a
//! different mechanism from [`super::screen_mode`]'s X11 one. Wayland offers
//! no framebuffer to resize and KWin exposes no output management on D-Bus,
//! so neither of those applies — see `screen_mode`'s own notes for what was
//! ruled out and why.
//!
//! What does work, measured against KWin 6.8.4:
//!
//! - `vkms` is an in-tree kernel virtual display. Loaded, KWin adopts its
//!   output at once as `Virtual-1` and parks it beside the physical screens.
//! - `kscreen-doctor` can then add a mode of *any shape* to it, which is
//!   safe here and not on a real monitor: nothing is behind this output to
//!   be driven out of range, so the failure `screen_mode::Plan::Scaled`
//!   exists to avoid cannot happen.
//!
//! # The shape of the thing
//!
//! A client asks for a size, a mode that size is added, the output is
//! switched to it, and Sunshine — pinned to the output by *name* — captures
//! it. The virtual output is the only screen in the stream, so the person
//! sitting at the host keeps their own monitors untouched, which is the one
//! way this is better than the X11 path rather than merely different.
//!
//! # What `kscreen-doctor` wants
//!
//! Every other setting it takes is `WIDTHxHEIGHT@RATE`. A custom mode is
//! not: it is `width.height.rate-in-mHz.blanking`, dot-separated, with
//! blanking `reduced` or `full`. Transcribed from `--help`, which itself
//! needs `QT_QPA_PLATFORM=offscreen` or it aborts with no output at all.
//!
//! A requested size is snapped to a multiple of 8: ask for 2388x1668 and
//! 2384x1668 comes back. That is 0.17% off, which
//! [`super::virtual_screen::best_mode`] counts as the same shape, so it
//! streams without bars.
//!
//! # Proved by streaming it
//!
//! An iPad Pro 11 mode on the virtual output, Sunshine pinned to it, and
//! Moonlight connected from another machine:
//!
//! ```text
//! [kwingrab] Screencasting output name Virtual-1 position 6880x0 resolution 2384x1668
//! [pipewire] Streaming display 'Virtual-1' offset: 6880x0 resolution: 2384x1668
//! ```
//!
//! Two things that settles. **Sunshine's `output_name` takes a name**, not
//! only the index it ships with — which matters, because an index would move
//! the moment this output appears. And **vkms is cheap enough**: compositing
//! and encoding 2384x1668 cost `kwin_wayland` 0.5-5% of a core, Sunshine
//! under 3%, and the GPU 2-3% with 8-9% of its encoder. Software
//! composition was the open worry and it is not one, so `evdi` stays a
//! fallback rather than the plan.
//!
//! The mode is 60Hz, so a client asking for more is told the pacing is
//! disabled and gets 60. That is the right trade for a desktop being read
//! and the wrong one for a game, which is a reason this is opt-in.

// Only Linux calls any of this, but it is compiled everywhere for the reason
// `screen_mode` gives beside it: reading `kscreen-doctor` output is plain
// text handling, and those tests are worth running on whichever machine the
// work is being done on rather than only in CI.
#![cfg_attr(not(target_os = "linux"), allow(dead_code))]

use std::process::Command;

/// The output a freshly loaded `vkms` presents. KWin names it after the
/// connector, and vkms only ever makes one.
pub const OUTPUT_NAME: &str = "Virtual-1";

/// The kernel modules that can provide a virtual display, best first.
///
/// `vkms` is in-tree and needs no third-party packaging. `evdi` is
/// DisplayLink's and is built for exactly this, so it is the fallback if
/// vkms turns out too slow — its buffers are not software-composited the
/// same way.
pub const MODULES: &[&str] = &["vkms", "evdi"];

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

    for line in plain.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("Output: ") {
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
            let (listed, current) = parse_modes(modes);
            output.modes = listed;
            output.current = current;
        } else if let Some(custom) = trimmed.strip_prefix("Custom modes:") {
            // "None", or the modes themselves. Only the count is needed,
            // because that is all `removeCustomMode` takes.
            let custom = custom.trim();
            output.custom_modes = if custom.is_empty() || custom == "None" {
                0
            } else {
                custom.split_whitespace().count()
            };
        }
    }
    outputs
}

/// The sizes in a `Modes:` line, and which one is current.
///
/// Each entry is `<id>:<width>x<height>@<rate>`, with `*` marking the
/// current mode and `!` the preferred one.
fn parse_modes(line: &str) -> (Vec<Mode>, Option<(u32, u32)>) {
    let mut modes: Vec<Mode> = Vec::new();
    let mut current = None;
    for entry in line.split_whitespace() {
        let Some((id, rest)) = entry.split_once(':') else {
            continue;
        };
        let Ok(id) = id.parse::<u32>() else { continue };
        let is_current = rest.contains('*');
        let size = rest
            .split('@')
            .next()
            .and_then(|size| size.split_once('x'))
            .and_then(|(w, h)| Some((w.parse().ok()?, h.trim().parse().ok()?)));
        if let Some(size) = size {
            if is_current {
                current = Some(size);
            }
            // The same size appears at several rates; the first is enough,
            // and keeping all of them would make `offer` pick arbitrarily.
            if !modes.iter().any(|m| m.size == size) {
                modes.push(Mode { id, size });
            }
        }
    }
    (modes, current)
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

/// What this machine would use to make a virtual display, if anything.
pub fn module_available() -> Option<&'static str> {
    MODULES
        .iter()
        .copied()
        .find(|module| modinfo_says_present(module))
}

fn modinfo_says_present(module: &str) -> bool {
    Command::new("modinfo")
        .arg(module)
        .output()
        .is_ok_and(|out| out.status.success())
}

/// Whether the module is loaded right now.
pub fn module_loaded(module: &str) -> bool {
    std::fs::read_to_string("/proc/modules")
        .map(|modules| loaded_in(&modules, module))
        .unwrap_or(false)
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
        command.env(
            "XDG_RUNTIME_DIR",
            format!("/run/user/{}", unsafe { libc::getuid() }),
        );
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

/// Whether this machine is the kind that can do this at all.
///
/// KDE Wayland with a virtual-display module to hand. X11 is excluded on
/// purpose rather than by omission: [`super::screen_mode`] already does this
/// better there, by scaling a framebuffer without needing root or a second
/// output.
pub fn available() -> bool {
    on_wayland() && module_available().is_some()
}

/// Whether the session is Wayland.
///
/// Read from `WAYLAND_DISPLAY` as `screen_mode` reads it, so the two agree
/// on which of them owns a given session and neither claims both.
fn on_wayland() -> bool {
    std::env::var_os("WAYLAND_DISPLAY").is_some()
}

/// Sunshine settings that stream the virtual output.
///
/// By **name**, not by the index Sunshine ships with. An index is the wrong
/// thing here twice over: the output appearing shifts every index after it,
/// and the one it would shift onto is a real monitor — so a stream would
/// quietly show the wrong screen. Measured: Sunshine resolves the name and
/// logs `Screencasting output name Virtual-1`.
pub fn sunshine_settings() -> serde_json::Map<String, serde_json::Value> {
    [("output_name", OUTPUT_NAME)]
        .into_iter()
        .map(|(k, v)| (k.to_string(), serde_json::Value::from(v)))
        .collect()
}

/// What to put back when this is turned off.
pub fn sunshine_defaults() -> serde_json::Map<String, serde_json::Value> {
    [("output_name", "0")]
        .into_iter()
        .map(|(k, v)| (k.to_string(), serde_json::Value::from(v)))
        .collect()
}

/// The shell `pkexec` runs to load the module and keep it loaded.
///
/// Both halves in one prompt: loading it now is what this session needs, and
/// `/etc/modules-load.d` is what the next boot needs. Asking twice for one
/// decision is the kind of thing that makes a person say no.
pub fn load_script(module: &str) -> String {
    format!(
        "modprobe {module} && printf '%s\n' '{module}' > /etc/modules-load.d/dusk-{module}.conf"
    )
}

/// Load the virtual-display module, through the desktop's own prompt.
///
/// `pkexec` for the same reason `install::apply::linux_allow_input` uses it:
/// this writes under `/etc` and loads a kernel module, and polkit is how a
/// desktop asks for that without Dusk holding a password.
pub async fn load_module(module: &str) -> Result<(), String> {
    let run = super::service::run_for(
        "pkexec",
        &["sh", "-c", &load_script(module)],
        super::service::ELEVATED_TIMEOUT,
    )
    .await
    .map_err(|e| e.to_string())?;
    if !run.ok() {
        return Err(format!(
            "Dusk was not allowed to load the {module} virtual display."
        ));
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

/// Park the virtual output: no custom modes, not enabled.
///
/// Both, and in that order. A custom mode left behind accumulates, and an
/// output left enabled is a blank screen the person at the host has to keep
/// arranging around.
pub fn disable_output() -> Result<(), String> {
    let Some(output) = find()? else {
        // Nothing to park. Not an error: the module may never have loaded,
        // or something else may have unloaded it.
        return Ok(());
    };
    clear_custom_modes(&output)?;
    // Re-read: removing modes does not renumber outputs, but nothing here
    // should assume that twice in a row — see `Output::id`.
    if let Some(output) = find()? {
        if output.enabled {
            kscreen(&[&format!("output.{}.disable", output.id)])?;
        }
    }
    Ok(())
}

/// Give this machine a screen a stream can be the shape of.
pub async fn enable(
    api: &crate::sunshine::SunshineApi,
    credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    if !on_wayland() {
        return Err("This session is not Wayland.".into());
    }
    let module = module_available().ok_or(
        "This machine has no virtual display driver, so a stream cannot be given its own screen.",
    )?;
    if !module_loaded(module) {
        load_module(module).await?;
    }
    enable_output()?;

    api.save_config(credentials, sunshine_settings())
        .await
        .map_err(|e| e.to_string())?;
    // Sunshine picks its display when a stream starts, but it reads its
    // configuration only when it starts, so the restart is what makes the
    // setting exist at all.
    api.restart(credentials).await.map_err(|e| e.to_string())
}

/// Put the host's own screens back.
pub async fn disable(
    api: &crate::sunshine::SunshineApi,
    credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    clear_config(api, credentials).await?;
    api.restart(credentials).await.map_err(|e| e.to_string())?;
    disable_output()
}

/// Unpin Sunshine, without restarting.
///
/// Split from [`disable`] for the same reason `screen_mode::clear_config`
/// is: turning both mechanisms off should cost one restart, not two, and
/// each restart drops whatever is streaming.
///
/// Sunshine is unpinned before the output is parked, never after. While it
/// is still pinned to an output that has gone, a stream started in between
/// finds nothing to capture.
pub(super) async fn clear_config(
    api: &crate::sunshine::SunshineApi,
    credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    api.save_config(credentials, sunshine_defaults())
        .await
        .map_err(|e| e.to_string())
}

/// Whether `/proc/modules` lists `module`.
///
/// Matched on the first field rather than with `contains`, so `vkms` is not
/// found inside some other module's name.
fn loaded_in(proc_modules: &str, module: &str) -> bool {
    proc_modules
        .lines()
        .filter_map(|line| line.split_whitespace().next())
        .any(|name| name == module)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Real output from `kscreen-doctor -o` on Bazzite, KWin 6.8.4, with
    /// `vkms` loaded: one virtual output and two 3440x1440 monitors. Cut to
    /// the lines this parses, with the colour codes left in on the first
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

    /// `*` marks the current mode and `!` the preferred one. Reading the
    /// preferred one as current would have Dusk think it had already set a
    /// mode it had not.
    #[test]
    fn the_current_mode_is_the_starred_one_not_the_preferred_one() {
        let (modes, current) =
            parse_modes(" 1:3440x1440@59.96!  2:1920x1080@120.00*  3:1280x720@60.00 ");
        assert_eq!(current, Some((1920, 1080)));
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

    #[test]
    fn custom_modes_are_counted_so_they_can_be_removed_by_index() {
        let none = parse_outputs("Output: 1 Virtual-1 a\n\tCustom modes: None\n");
        assert_eq!(none[0].custom_modes, 0);
        let two = parse_outputs(
            "Output: 1 Virtual-1 a\n\tCustom modes: 2384x1668@59.96 2552x1179@59.96\n",
        );
        assert_eq!(two[0].custom_modes, 2);
    }

    #[test]
    fn nonsense_is_no_outputs_rather_than_a_panic() {
        assert!(parse_outputs("").is_empty());
        assert!(parse_outputs("command not found").is_empty());
        // An id that is not a number is skipped, not guessed at.
        assert!(parse_outputs("Output: eDP-1 something\n").is_empty());
    }

    /// The argument order and units cost a round trip each to discover, so
    /// they are pinned: dots not `x`, rate in mHz not Hz, blanking last.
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

    /// Real `/proc/modules` lines. Matched on the first field so a module
    /// whose name merely contains another's is not a false positive.
    #[test]
    fn a_loaded_module_is_found_by_name_not_by_substring() {
        let modules = "vkms 32768 2 - Live 0x0000000000000000\nsnd_hda_core 139264 1 - Live 0x0\n";
        assert!(loaded_in(modules, "vkms"));
        assert!(!loaded_in(modules, "snd_hda"));
        assert!(!loaded_in(modules, "evdi"));
        assert!(!loaded_in("", "vkms"));
    }

    /// The script is one prompt doing both halves: a person asked twice for
    /// one decision says no the second time.
    #[test]
    fn the_elevated_script_loads_now_and_at_the_next_boot() {
        let script = load_script("vkms");
        assert!(script.starts_with("modprobe vkms"));
        assert!(script.contains("/etc/modules-load.d/dusk-vkms.conf"));
        // Namespaced, so Dusk never overwrites a file the distribution or
        // the person put there for the same module.
        assert!(!script.contains("/etc/modules-load.d/vkms.conf"));
    }

    /// Pinned by *name*. An index would move the moment this output appears,
    /// and would land on a real monitor — a stream showing the wrong screen
    /// rather than failing, which is the worse of the two.
    #[test]
    fn sunshine_is_pinned_to_the_output_by_name() {
        let settings = sunshine_settings();
        assert_eq!(
            settings.get("output_name").and_then(|v| v.as_str()),
            Some(OUTPUT_NAME)
        );
        assert_eq!(
            sunshine_defaults()
                .get("output_name")
                .and_then(|v| v.as_str()),
            Some("0")
        );
        // Every key set on the way in is put back on the way out, or the
        // host keeps a setting nobody asked for.
        let mut set: Vec<_> = sunshine_settings().keys().cloned().collect();
        let mut unset: Vec<_> = sunshine_defaults().keys().cloned().collect();
        set.sort();
        unset.sort();
        assert_eq!(set, unset);
    }
}
