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

use super::kscreen::{self, OUTPUT_NAME};

/// The kernel modules that can provide a virtual display, best first.
///
/// `vkms` is in-tree and needs no third-party packaging. `evdi` is
/// DisplayLink's and is built for exactly this, so it is the fallback if
/// vkms turns out too slow — its buffers are not software-composited the
/// same way.
pub const MODULES: &[&str] = &["vkms", "evdi"];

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
    kscreen::enable_output()?;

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
    kscreen::disable_output()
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

    /// `*` marks the current mode and `!` the preferred one. Reading the
    /// preferred one as current would have Dusk think it had already set a
    /// mode it had not.
    /// The argument order and units cost a round trip each to discover, so
    /// they are pinned: dots not `x`, rate in mHz not Hz, blanking last.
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
