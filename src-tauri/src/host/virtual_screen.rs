//! Streaming from the virtual display, sized to whoever connects.
//!
//! A Windows host with the virtual display driver installed can stream a
//! screen that is the connecting machine's shape, so a 3440x1440 ultrawide
//! gets a 3440x1440 desktop with no bars, whatever the host's own monitor is.
//! Three things make that happen, and this module owns all three:
//!
//! - **The driver has to know the size.** It only offers the modes listed in
//!   its settings file, and only rereads that file when its device restarts,
//!   which needs administrator rights. Asking mid-stream would put a prompt
//!   on a screen nobody is looking at, so the list is written once, when the
//!   setting is turned on, and is generous: [`MODES`] covers the screens
//!   people actually have.
//! - **Sunshine has to stream it.** `output_name` picks the display and
//!   `dd_configuration_option` makes it the only one for the length of a
//!   stream, at the client's resolution and refresh rate. Sunshine has no
//!   API that lists displays, so the virtual one's id is read from the list
//!   it logs at startup.
//! - **The client has to ask for a size the driver has.** A mode the driver
//!   does not list makes Sunshine undo the whole display change and stream
//!   the physical monitor instead. So the host answers the client's
//!   question about size with the closest mode it really has; see
//!   [`best_mode`].
//!
//! Only Windows has the driver, so elsewhere most of this goes unused — but
//! the *setting* is not Windows-only. Linux reaches the same end by changing
//! the mode of the output the host is really using, which is a different
//! enough mechanism to live in [`super::screen_mode`]; this module stays the
//! front door, and [`best_mode`] is shared by both. macOS has neither.
#![cfg_attr(not(windows), allow(dead_code))]

/// Screen sizes written into the driver's list, in real pixels.
///
/// The common monitors in each shape, plus the laptops and handhelds whose
/// panels are a size of their own. A size missing here still streams, just
/// at the nearest listed size of the same shape.
///
/// **There is room for about thirty of these**, and adding one means taking
/// one out — see [`MAX_MODES`], which is a measured limit of the driver and
/// not a preference. What the list has to cover is every *shape*, because
/// [`best_mode`] answers a size it does not hold with the largest listed one
/// of the same shape that fits inside it: a shape missing streams with bars,
/// a size missing streams slightly smaller and nobody can see it. So the
/// sizes below are the smallest of each shape that serve the rest, which is
/// why several obvious panels — 1600x900, 3200x1800, 1440x900, 1680x1050,
/// 2880x1800, 3840x2400, 5120x2160, 2880x1920, 3000x2000 — are deliberately
/// absent: each is the same shape as one still here that fits within it.
pub const MODES: &[(u32, u32)] = &[
    // 16:9
    (1280, 720),
    (1920, 1080),
    (2560, 1440),
    (3840, 2160),
    // 16:10, and the Steam Deck
    (1280, 800),
    (1920, 1200),
    (2560, 1600),
    // Ultrawide. 2560x1080 is also the shape of 5120x2160.
    (2560, 1080),
    (3440, 1440),
    (3840, 1600),
    // Super ultrawide
    (3840, 1080),
    (5120, 1440),
    // 3:2, which serves the larger Surfaces by fitting inside them.
    (2256, 1504),
    // MacBooks
    (2560, 1664),
    (2880, 1864),
    (3024, 1964),
    (3456, 2234),
    // iPads. A tablet watching a desktop is the shape nothing else here
    // covers: the nearest listed mode for an 11-inch iPad was 2256x1504,
    // which is 3:2 against the iPad's 1.43 and so streams with bars on a
    // device whose whole appeal is that the desktop fills it.
    (2048, 1536),
    (2266, 1488),
    (2360, 1640),
    (2388, 1668),
    (2420, 1668),
    (2732, 2048),
    (2752, 2064),
    // iPhones, which are 19.5:9 and were otherwise offered 16:9 or an
    // ultrawide mode — the first bars a phone, the second crops it.
    (2532, 1170),
    (2556, 1179),
    (2622, 1206),
    (2778, 1284),
    (2796, 1290),
    (2868, 1320),
];

/// Refresh rates offered at every size. Sunshine sets the client's frame
/// rate along with its size, and a rate the driver lacks fails the same way
/// a size does.
///
/// Only two, because the driver multiplies: it offers every size at every
/// rate, and past roughly 75 modes it cannot report its monitor at all — its
/// log says "Input buffer is too small for target modes", then "Failed to
/// report monitor arrival", and there is no virtual screen to stream.
/// Measured on 25.7.23: 24 sizes at three rates (72 modes) works, 26 at three
/// (78) does not. 60 and 120 are what clients stream at; a client asking for
/// another rate falls back to the host's own screen, which is the same as
/// before this list existed.
pub const RATES: &[u32] = &[60, 120];

/// The most modes (sizes times rates) written into the driver's list. Below
/// the measured limit of about 75, with room for the driver's own EDID modes.
const MAX_MODES: usize = 64;

/// The name the driver's built-in EDID gives its monitor, which is what
/// Sunshine logs as the display's friendly name.
const FRIENDLY_NAME: &str = "VDD by MTT";

/// What Sunshine logs just before the displays it can see.
const DEVICES_MARKER: &str = "Currently available display devices:";

/// Sunshine settings that stream the virtual display at the client's size.
///
/// `ensure_only_display` turns the host's other monitors off for the length
/// of a stream: without that, Windows keeps the taskbar and new windows on
/// the primary monitor, and the stream shows an empty desktop. Resolution
/// and refresh rate are left at Sunshine's default, `auto`, which is "what
/// the client asked for", but written so a value set by hand cannot quietly
/// undo the setting.
pub fn sunshine_settings(device_id: &str) -> serde_json::Map<String, serde_json::Value> {
    [
        ("output_name", device_id),
        ("dd_configuration_option", "ensure_only_display"),
        ("dd_resolution_option", "auto"),
        ("dd_refresh_rate_option", "auto"),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_string(), serde_json::Value::from(v)))
    .collect()
}

/// Sunshine settings that put streaming back on the host's own screen.
pub fn sunshine_defaults() -> serde_json::Map<String, serde_json::Value> {
    [("output_name", ""), ("dd_configuration_option", "disabled")]
        .into_iter()
        .map(|(k, v)| (k.to_string(), serde_json::Value::from(v)))
        .collect()
}

/// The size to stream at for a client whose screen is `want`, from the
/// sizes the driver has.
///
/// Its own size if the driver has it. Otherwise the largest listed size of
/// the same shape that fits inside it, which streams without bars and is
/// scaled up by the client; then the largest that fits at all; and for a
/// screen smaller than anything listed, the smallest of its shape. `None`
/// when nothing is close enough to be better than the host's own screen.
pub fn best_mode(want: (u32, u32), have: &[(u32, u32)]) -> Option<(u32, u32)> {
    if have.contains(&want) {
        return Some(want);
    }
    let (w, h) = (u64::from(want.0), u64::from(want.1));
    // Within 1%: 2560x1600 and 1440x900 are the same shape; 1366x768 and
    // 1920x1080 are not quite, but close enough that nobody sees the bars.
    let same_shape = |&&(mw, mh): &&(u32, u32)| {
        let (a, b) = (u64::from(mw) * h, u64::from(mh) * w);
        a.abs_diff(b) * 100 <= a.max(b)
    };
    let fits = |&&(mw, mh): &&(u32, u32)| mw <= want.0 && mh <= want.1;
    let area = |&&(mw, mh): &&(u32, u32)| u64::from(mw) * u64::from(mh);

    have.iter()
        .filter(same_shape)
        .filter(fits)
        .max_by_key(area)
        .or_else(|| have.iter().filter(fits).max_by_key(area))
        .or_else(|| have.iter().filter(same_shape).min_by_key(area))
        .copied()
}

/// The sizes listed in the driver's settings file.
pub fn listed_modes(xml: &str) -> Vec<(u32, u32)> {
    let Some(block) = inner(xml, "resolutions") else {
        return Vec::new();
    };
    let mut modes = Vec::new();
    let mut rest = block;
    while let Some(entry) = inner(rest, "resolution") {
        let size = (number(entry, "width"), number(entry, "height"));
        if let (Some(w), Some(h)) = size {
            if !modes.contains(&(w, h)) {
                modes.push((w, h));
            }
        }
        // Past this entry's closing tag, to the next one.
        let end = rest.find("</resolution>").map_or(rest.len(), |i| i + 13);
        rest = &rest[end..];
    }
    modes
}

/// The driver's settings with [`MODES`] added to its sizes and its rates
/// replaced by [`RATES`], kept under [`MAX_MODES`] in all.
///
/// Everything already listed stays, so a size someone added by hand is not
/// lost, and everything outside the two lists is left exactly as it was.
/// A file that is missing or not the driver's starts from the driver's own
/// defaults.
pub fn with_modes(xml: Option<&str>) -> String {
    let xml = match xml {
        Some(xml) if xml.contains("</vdd_settings>") => xml,
        _ => DEFAULT_SETTINGS,
    };

    // The rates are replaced rather than added to: the list the driver ships
    // with has ten, and ten rates at this many sizes is far past what the
    // driver can report. See [`RATES`].
    let rates: Vec<u32> = RATES.to_vec();

    // Dusk's sizes first, then any the file already listed, while they fit.
    let mut modes: Vec<(u32, u32)> = MODES.to_vec();
    for mode in listed_modes(xml) {
        if !modes.contains(&mode) {
            modes.push(mode);
        }
    }
    modes.truncate(MAX_MODES / rates.len());

    let mut resolutions = String::from("<resolutions>\n");
    for (w, h) in &modes {
        resolutions.push_str(&format!(
            "        <resolution>\n            <width>{w}</width>\n            \
             <height>{h}</height>\n            <refresh_rate>60</refresh_rate>\n        \
             </resolution>\n"
        ));
    }
    resolutions.push_str("    </resolutions>");

    let mut global = String::from("<global>\n");
    for rate in &rates {
        global.push_str(&format!(
            "        <g_refresh_rate>{rate}</g_refresh_rate>\n"
        ));
    }
    global.push_str("    </global>");

    let xml = replace_block(xml, "global", &global);
    replace_block(&xml, "resolutions", &resolutions)
}

/// The virtual display's id in the list Sunshine logs at startup: what its
/// `output_name` setting wants. The last list in the log, since the log
/// may hold more than one start.
pub fn device_id_from_log(log: &str) -> Option<String> {
    let at = log.rfind(DEVICES_MARKER)? + DEVICES_MARKER.len();
    let list: Vec<serde_json::Value> = serde_json::Deserializer::from_str(&log[at..])
        .into_iter()
        .next()?
        .ok()?;
    list.iter()
        .find(|device| {
            device
                .get("friendly_name")
                .and_then(|n| n.as_str())
                .is_some_and(|n| n.trim().eq_ignore_ascii_case(FRIENDLY_NAME))
        })
        .and_then(|device| device.get("device_id")?.as_str())
        .filter(|id| !id.is_empty())
        .map(str::to_string)
}

// ---------------------------------------------------------------- xml bits
//
// The driver's file is small, flat and written by hand as often as not, with
// comments a parser and writer would reorder or drop. Editing only the two
// blocks Dusk owns, as text, leaves the rest exactly as someone left it.

/// The text between `<tag>` and `</tag>`, first occurrence.
fn inner<'a>(xml: &'a str, tag: &str) -> Option<&'a str> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let start = xml.find(&open)? + open.len();
    let end = start + xml[start..].find(&close)?;
    Some(&xml[start..end])
}

fn number(xml: &str, tag: &str) -> Option<u32> {
    inner(xml, tag)?.trim().parse().ok()
}

#[cfg(test)]
fn all_numbers(xml: &str, tag: &str) -> Vec<u32> {
    let close = format!("</{tag}>");
    let mut found = Vec::new();
    let mut rest = xml;
    while let Some(value) = inner(rest, tag) {
        if let Ok(n) = value.trim().parse() {
            if !found.contains(&n) {
                found.push(n);
            }
        }
        let end = rest.find(&close).map_or(rest.len(), |i| i + close.len());
        rest = &rest[end..];
    }
    found
}

/// `xml` with the whole `<tag>…</tag>` block replaced by `block`, or with
/// `block` added before the closing root tag if there was none.
fn replace_block(xml: &str, tag: &str, block: &str) -> String {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    if let Some(start) = xml.find(&open) {
        if let Some(len) = xml[start..].find(&close) {
            let end = start + len + close.len();
            return format!("{}{}{}", &xml[..start], block, &xml[end..]);
        }
    }
    match xml.rfind("</vdd_settings>") {
        Some(at) => format!("{}    {}\n{}", &xml[..at], block, &xml[at..]),
        None => xml.to_string(),
    }
}

/// The driver's own defaults, as its package ships them, minus the comments.
const DEFAULT_SETTINGS: &str = "<?xml version='1.0' encoding='utf-8'?>
<vdd_settings>
    <monitors>
        <count>1</count>
    </monitors>
    <gpu>
        <friendlyname>default</friendlyname>
    </gpu>
    <global>
    </global>
    <resolutions>
    </resolutions>
    <options>
        <CustomEdid>false</CustomEdid>
        <PreventSpoof>false</PreventSpoof>
        <EdidCeaOverride>false</EdidCeaOverride>
        <HardwareCursor>true</HardwareCursor>
        <SDR10bit>false</SDR10bit>
        <HDRPlus>false</HDRPlus>
        <logging>false</logging>
        <debuglogging>false</debuglogging>
    </options>
</vdd_settings>
";

// ----------------------------------------------------------------- windows

/// Turn streaming from the virtual display on: list the sizes, restart the
/// driver so it reads them, then point Sunshine at it. One administrator
/// prompt, for the restart.
#[cfg(windows)]
pub async fn enable(
    api: &crate::sunshine::SunshineApi,
    credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    use crate::host::service;
    use crate::install::display_driver;

    let instance =
        display_driver::instance_id().ok_or("Install the virtual display first, from Setup.")?;

    let target = display_driver::settings_file();
    let current = std::fs::read_to_string(&target).ok();
    let staged = std::env::temp_dir().join("dusk-vdd_settings.xml");
    std::fs::write(&staged, with_modes(current.as_deref()))
        .map_err(|e| format!("could not write the display settings: {e}"))?;

    let script = restart_script(
        &staged.to_string_lossy(),
        &target.to_string_lossy(),
        &instance,
    );
    let run = service::run_elevated(
        "powershell.exe",
        &[
            "-NoProfile",
            "-NonInteractive",
            "-EncodedCommand",
            &service::encode_powershell(&script),
        ],
        service::ELEVATED_TIMEOUT,
    )
    .await
    .map_err(|e| e.to_string())?;
    let _ = std::fs::remove_file(&staged);
    if !run.ok() {
        return Err("Windows did not let Dusk set up the virtual display.".into());
    }

    // Sunshine only lists displays as it starts, and it has to see the
    // driver's new modes too, so it is restarted before the log is read.
    let log = sunshine_log().ok_or("Dusk could not find the host's log.")?;
    let before = modified(&log);
    api.restart(credentials).await.map_err(|e| e.to_string())?;
    let device_id = wait_for_device_id(&log, before)
        .await
        .ok_or("The host did not see the virtual display. Restart this machine and try again.")?;

    api.save_config(credentials, sunshine_settings(&device_id))
        .await
        .map_err(|e| e.to_string())?;
    api.restart(credentials).await.map_err(|e| e.to_string())
}

/// Turn it off: streams show the host's own screen again. The driver's list
/// is left alone; it costs nothing and saves a prompt if it is turned back
/// on.
#[cfg(windows)]
pub async fn disable(
    api: &crate::sunshine::SunshineApi,
    credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    api.save_config(credentials, sunshine_defaults())
        .await
        .map_err(|e| e.to_string())?;
    api.restart(credentials).await.map_err(|e| e.to_string())
}

// ------------------------------------------------------------------- linux

/// Linux has two mechanisms and they are not interchangeable.
///
/// On X11, [`super::screen_mode`] scales the framebuffer of the output the
/// host is really using: no root, no second output, but the person sitting
/// there watches their screen change for the length of the stream.
///
/// On Wayland there is no framebuffer to scale and KWin manages no outputs
/// over D-Bus, so [`super::virtual_output`] gives the stream a screen of its
/// own from a kernel virtual display instead — which leaves the host's
/// monitors alone, and costs a polkit prompt once.
///
/// Wayland is checked first because a Wayland session is the case
/// `screen_mode` refuses outright, so there is nothing to fall back to.
#[cfg(target_os = "linux")]
pub async fn enable(
    api: &crate::sunshine::SunshineApi,
    credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    if super::virtual_output::available() {
        return super::virtual_output::enable(api, credentials).await;
    }
    super::screen_mode::enable(api, credentials).await
}

/// Turn both off, whichever is on.
///
/// Not "the one that `available` says", because what is available can change
/// between turning it on and turning it off — a module unloaded, a session
/// swapped — and the half left behind would be a Sunshine pinned to an
/// output that no longer exists.
#[cfg(target_os = "linux")]
pub async fn disable(
    api: &crate::sunshine::SunshineApi,
    credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    // Both configurations are cleared, then the host is restarted once.
    // Each mechanism's own `disable` restarts, and two restarts is not
    // merely slow — each one drops whatever is streaming.
    let wayland = super::virtual_output::clear_config(api, credentials).await;
    let x11 = super::screen_mode::clear_config(api, credentials).await;
    let restarted = api.restart(credentials).await.map_err(|e| e.to_string());
    // The output is parked after the restart, so Sunshine is already
    // unpinned by the time it goes.
    let parked = super::kscreen::disable_output();
    wayland.and(x11).and(restarted).and(parked)
}

// ----------------------------------------------------------- everywhere else

#[cfg(not(any(windows, target_os = "linux")))]
pub async fn enable(
    _api: &crate::sunshine::SunshineApi,
    _credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    Err("This machine cannot give a stream a screen of its own size.".into())
}

#[cfg(not(any(windows, target_os = "linux")))]
pub async fn disable(
    _api: &crate::sunshine::SunshineApi,
    _credentials: &crate::sunshine::Credentials,
) -> Result<(), String> {
    Ok(())
}

/// The sizes a stream can be given right now, for answering a client.
///
/// Empty when they cannot be read, which makes [`best_mode`] answer `None`
/// and the host offer its own screen size instead.
pub fn current_modes() -> Vec<(u32, u32)> {
    #[cfg(windows)]
    {
        std::fs::read_to_string(crate::install::display_driver::settings_file())
            .map(|xml| listed_modes(&xml))
            .unwrap_or_default()
    }
    #[cfg(target_os = "linux")]
    {
        if super::virtual_output::available() {
            // The virtual output takes a mode of any shape, so nothing here
            // bounds what can be offered; `offer_for` answers directly.
            return Vec::new();
        }
        super::screen_mode::modes()
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    Vec::new()
}

/// The size to offer a client whose screen is `want`, or `None` to leave it
/// to the host's own screen size.
///
/// Windows is bounded by the sizes written into the driver's list, so the
/// answer is the nearest of those. Linux can scale the framebuffer to
/// anything, so the answer is the client's own size.
pub fn offer_for(want: (u32, u32)) -> Option<(u32, u32)> {
    #[cfg(windows)]
    {
        best_mode(want, &current_modes())
    }
    #[cfg(target_os = "linux")]
    {
        if super::virtual_output::available() {
            return super::kscreen::offer(want)
                .map_err(|err| eprintln!("dusk: could not size the virtual display: {err}"))
                .ok();
        }
        super::screen_mode::offer_for(want)
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        let _ = want;
        None
    }
}

/// How this machine can size a stream's screen to the device watching: the
/// virtual display on Windows, the real output's mode on Linux, and nothing
/// on macOS.
pub fn mechanism() -> crate::model::ScreenMechanism {
    use crate::model::ScreenMechanism;
    #[cfg(windows)]
    {
        if crate::install::display_driver::installed() {
            return ScreenMechanism::VirtualDisplay;
        }
    }
    #[cfg(target_os = "linux")]
    {
        // A screen of its own, as on Windows — the host's monitors are not
        // touched — so it reports as the same mechanism rather than a third.
        if super::virtual_output::available() {
            return ScreenMechanism::VirtualDisplay;
        }
        if super::screen_mode::available() {
            return ScreenMechanism::HostOutput;
        }
    }
    ScreenMechanism::None
}

/// Copy the new list into place and restart the driver's device. `pnputil`
/// has restarted devices since Windows 10 2004; the device is disabled and
/// enabled again where it cannot.
#[cfg_attr(not(windows), allow(dead_code))]
fn restart_script(staged: &str, target: &str, instance: &str) -> String {
    use crate::host::service::powershell_quote as q;
    format!(
        "$ErrorActionPreference = 'Stop'\n\
         New-Item -ItemType Directory -Force -Path (Split-Path {target}) | Out-Null\n\
         Copy-Item -LiteralPath {staged} -Destination {target} -Force\n\
         & pnputil.exe /restart-device {instance} | Out-Null\n\
         if ($LASTEXITCODE -ne 0) {{\n\
         \x20   Disable-PnpDevice -InstanceId {instance} -Confirm:$false\n\
         \x20   Enable-PnpDevice -InstanceId {instance} -Confirm:$false\n\
         }}\n\
         exit 0",
        target = q(target),
        staged = q(staged),
        instance = q(instance),
    )
}

#[cfg(windows)]
fn sunshine_log() -> Option<std::path::PathBuf> {
    std::env::var_os("ProgramFiles")
        .map(|base| std::path::PathBuf::from(base).join(r"Sunshine\config\sunshine.log"))
}

#[cfg(windows)]
fn modified(path: &std::path::Path) -> Option<std::time::SystemTime> {
    std::fs::metadata(path).and_then(|m| m.modified()).ok()
}

/// Wait for Sunshine to start again and log the virtual display. Sunshine
/// starts its log afresh each time, so a log changed since `before` that
/// names the display is from this start.
#[cfg(windows)]
async fn wait_for_device_id(
    log: &std::path::Path,
    before: Option<std::time::SystemTime>,
) -> Option<String> {
    for _ in 0..60 {
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        if before.is_some() && modified(log) <= before {
            continue;
        }
        if let Some(id) = std::fs::read_to_string(log)
            .ok()
            .and_then(|text| device_id_from_log(&text))
        {
            return Some(id);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    const SHIPPED: &str = include_str!("../../tests/fixtures/vdd_settings.xml");

    #[test]
    fn the_shipped_file_lists_its_five_sizes() {
        assert_eq!(
            listed_modes(SHIPPED),
            vec![
                (800, 600),
                (1366, 768),
                (1920, 1080),
                (2560, 1440),
                (3840, 2160)
            ]
        );
    }

    #[test]
    fn adding_modes_keeps_what_was_there_and_adds_the_ultrawide() {
        let xml = with_modes(Some(SHIPPED));
        let modes = listed_modes(&xml);
        assert!(modes.contains(&(800, 600)), "a size already listed stays");
        assert!(modes.contains(&(3440, 1440)));
        for mode in MODES {
            assert!(modes.contains(mode), "{mode:?} missing");
        }
        assert_eq!(
            modes.iter().filter(|m| **m == (1920, 1080)).count(),
            1,
            "a size in both lists is listed once"
        );
    }

    #[test]
    fn the_written_list_stays_under_what_the_driver_can_report() {
        let xml = with_modes(Some(SHIPPED));
        let rates = all_numbers(inner(&xml, "global").unwrap(), "g_refresh_rate");
        assert_eq!(
            rates, RATES,
            "the shipped ten rates are replaced, not added to"
        );
        let modes = listed_modes(&xml);
        assert!(
            modes.len() * rates.len() <= MAX_MODES,
            "{} modes",
            modes.len() * rates.len()
        );
    }

    #[test]
    fn adding_modes_keeps_the_options_and_comments() {
        let xml = with_modes(Some(SHIPPED));
        let rates = all_numbers(inner(&xml, "global").unwrap(), "g_refresh_rate");
        assert!(rates.contains(&60) && rates.contains(&120));
        assert!(xml.contains("<HardwareCursor>true</HardwareCursor>"));
        assert!(xml.contains("Custom Edid should be named"));
        assert!(xml.contains("<count>1</count>"));
        assert_eq!(xml.matches("<resolutions>").count(), 1);
        assert_eq!(xml.matches("<global>").count(), 1);
    }

    #[test]
    fn adding_modes_twice_changes_nothing_the_second_time() {
        let once = with_modes(Some(SHIPPED));
        assert_eq!(with_modes(Some(&once)), once);
    }

    #[test]
    fn a_missing_or_foreign_file_starts_from_the_drivers_defaults() {
        for xml in [None, Some(""), Some("<html></html>")] {
            let written = with_modes(xml);
            assert!(written.contains("</vdd_settings>"));
            assert!(listed_modes(&written).contains(&(3440, 1440)));
        }
    }

    #[test]
    fn a_file_without_the_blocks_gets_them_inside_the_root() {
        let xml = "<vdd_settings>\n    <monitors><count>1</count></monitors>\n</vdd_settings>\n";
        let written = with_modes(Some(xml));
        assert!(listed_modes(&written).contains(&(3440, 1440)));
        assert!(written.trim_end().ends_with("</vdd_settings>"));
        assert!(written.contains("<count>1</count>"));
    }

    #[test]
    fn a_listed_size_is_streamed_as_it_is() {
        assert_eq!(best_mode((3440, 1440), MODES), Some((3440, 1440)));
        assert_eq!(best_mode((1280, 800), MODES), Some((1280, 800)));
    }

    #[test]
    fn an_unlisted_size_gets_the_largest_of_its_shape_that_fits() {
        // A 16:9 screen between two listed 16:9 sizes takes the smaller.
        let have = [(1920, 1080), (2560, 1440), (3840, 2160)];
        assert_eq!(best_mode((3000, 1688), &have), Some((2560, 1440)));
        // 1366x768 is close enough to 16:9 to take 1280x720 over nothing.
        assert_eq!(best_mode((1366, 768), MODES), Some((1280, 720)));
        // A 5K ultrawide not in the list takes the 21:9 size under it.
        assert_eq!(best_mode((4000, 1674), MODES), Some((3840, 1600)));
    }

    #[test]
    fn a_shape_with_nothing_listed_gets_the_largest_that_fits() {
        // 5:4, which nothing here is: the old square monitors predate every
        // shape in the list. This was 2048x1536 until the iPads were added,
        // and 4:3 stopped being an unlisted shape.
        assert_eq!(best_mode((1280, 1024), MODES), Some((1280, 800)));
    }

    #[test]
    fn a_screen_smaller_than_everything_gets_the_smallest_of_its_shape() {
        assert_eq!(best_mode((1024, 576), MODES), Some((1280, 720)));
        assert_eq!(best_mode((640, 480), &[(1920, 1080)]), None);
    }

    #[test]
    fn nothing_listed_means_no_answer() {
        assert_eq!(best_mode((3440, 1440), &[]), None);
    }

    #[test]
    fn the_device_id_is_found_by_the_drivers_monitor_name() {
        let log = r#"[2026-10-20 09:00:00.000]: Info: Sunshine version: v2026.914.233613
[2026-10-20 09:00:00.100]: Info: Currently available display devices:
[
  {
    "device_id": "{11111111-2222-3333-4444-555555555555}",
    "display_name": "\\\\.\\DISPLAY1",
    "friendly_name": "AW3423DW",
    "info": {"primary": true}
  },
  {
    "device_id": "{daeac860-f4db-5208-b1f5-cf59444fb768}",
    "display_name": "",
    "friendly_name": "VDD by MTT",
    "info": null
  }
]
[2026-10-20 09:00:00.200]: Info: Configuration UI available at [https://localhost:47990]
"#;
        assert_eq!(
            device_id_from_log(log).as_deref(),
            Some("{daeac860-f4db-5208-b1f5-cf59444fb768}")
        );
    }

    #[test]
    fn the_last_start_in_the_log_is_the_one_believed() {
        let entry = |id: &str| {
            format!(
                "Info: Currently available display devices:\n[{{\"device_id\":\"{id}\",\"friendly_name\":\"VDD by MTT\"}}]\n"
            )
        };
        let log = entry("{old}") + &entry("{new}");
        assert_eq!(device_id_from_log(&log).as_deref(), Some("{new}"));
    }

    #[test]
    fn a_log_without_the_virtual_display_has_no_id() {
        assert_eq!(device_id_from_log("nothing here"), None);
        let log = "Currently available display devices:\n[{\"device_id\":\"{x}\",\"friendly_name\":\"DELL\"}]";
        assert_eq!(device_id_from_log(log), None);
        assert_eq!(
            device_id_from_log("Currently available display devices:\n[ truncated"),
            None
        );
    }

    #[test]
    fn the_settings_stream_only_the_virtual_display_at_the_clients_size() {
        let s = sunshine_settings("{abc}");
        assert_eq!(s["output_name"], "{abc}");
        assert_eq!(s["dd_configuration_option"], "ensure_only_display");
        assert_eq!(s["dd_resolution_option"], "auto");
        assert_eq!(s["dd_refresh_rate_option"], "auto");
        let d = sunshine_defaults();
        assert_eq!(d["output_name"], "");
        assert_eq!(d["dd_configuration_option"], "disabled");
    }

    #[test]
    fn the_restart_script_quotes_every_path_and_falls_back() {
        let s = restart_script(
            r"C:\T\a b.xml",
            r"C:\VirtualDisplayDriver\vdd_settings.xml",
            r"ROOT\DISPLAY\0000",
        );
        assert!(s.contains(r"-LiteralPath 'C:\T\a b.xml'"));
        assert!(s.contains(r"/restart-device 'ROOT\DISPLAY\0000'"));
        assert!(s.contains("Disable-PnpDevice"));
        assert!(s.starts_with("$ErrorActionPreference = 'Stop'"));
    }

    /// Every current iPad and iPhone gets a mode of its own shape.
    ///
    /// Dusk on a phone or tablet is remote desktop more than it is gaming,
    /// and a desktop that does not fill the panel is the whole feature
    /// missing. Before these sizes were listed, an 11-inch iPad was offered
    /// 2256x1504 — 3:2 against its 1.43 — and an iPhone 15 Pro was offered
    /// 1920x1080, which is 16:9 against its 19.5:9.
    ///
    /// Checked as "same shape", not "exactly equal": a mode of the right
    /// shape scales without bars, which is what matters.
    #[test]
    fn a_phone_or_tablet_is_offered_its_own_shape() {
        let devices = [
            ("iPhone 15/16 Pro", (2556, 1179)),
            ("iPhone 15/16 Pro Max", (2796, 1290)),
            ("iPhone 16 Pro", (2622, 1206)),
            ("iPad Pro 11 (M2)", (2388, 1668)),
            ("iPad Pro 11 (M4)", (2420, 1668)),
            ("iPad Pro 13 (M4)", (2752, 2064)),
            ("iPad Air 11", (2360, 1640)),
            ("iPad mini 7", (2266, 1488)),
        ];
        for (name, want) in devices {
            let got = best_mode(want, MODES).unwrap_or_else(|| panic!("{name}: nothing offered"));
            let (a, b) = (
                u64::from(got.0) * u64::from(want.1),
                u64::from(got.1) * u64::from(want.0),
            );
            assert!(
                a.abs_diff(b) * 100 <= a.max(b),
                "{name}: {want:?} was offered {got:?}, which is a different shape"
            );
        }
    }

    /// The modes above are only reachable once the driver has reread its
    /// list, which happens when its device restarts. An install that had the
    /// setting on before these were added keeps the old list until it is
    /// turned off and on again.
    #[test]
    fn the_listed_modes_are_what_the_driver_is_given() {
        let xml = with_modes(None);
        let listed = listed_modes(&xml);
        for mode in MODES {
            assert!(
                listed.contains(mode),
                "{mode:?} was not written to the driver"
            );
        }
    }
}
