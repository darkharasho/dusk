//! Whether the host's focused window wants the pointer to itself.
//!
//! The only caller is the KWin observer, which is Linux-specific and lands
//! next, so on every platform this is currently unused — and dead-code
//! analysis does not count the tests below. The allow is about where the
//! first caller is rather than about whether this is real, the same reason
//! [`crate::session::ToClient`] carries one.
#![allow(dead_code)]
//!
//! A game that turns the camera with the mouse locks the pointer and reads
//! relative motion. A client sending absolute positions is ignored by it
//! outright, so the camera does not turn and nothing on either machine says
//! why. This decides, from what the host's compositor reports about its
//! active window, which of the two the stream should be sending.
//!
//! # Why fullscreen and a class, rather than the cursor
//!
//! The signal every other remote-desktop tool uses for this is the host's
//! *cursor*: hidden or locked means relative. It is the better signal — a
//! video player does not hide the cursor and a mouselook game always does —
//! and it is unavailable here. Pointer locking on Wayland is a request from
//! a client to the compositor with no third-party introspection, and KWin
//! does not surface it. So this works from fullscreen plus the window's
//! resource class, which is what KWin will tell us.
//!
//! That makes it a heuristic, and it will eventually be wrong about
//! something. Hence the manual override that outlasts it and the mode being
//! visible in the overlay rather than silent.
//!
//! # Default-allow, not an allow-list
//!
//! Measured on the Bazzite host, a Steam game reports `steam_app_5149240` —
//! the app id, a positive identifier rather than a generic class. It would be
//! tempting to key only on that. But a native game, or one launched through
//! Lutris or Heroic, reports something else entirely, and those are most of
//! the value beyond Steam. So an unknown fullscreen window is treated as a
//! game, and the things that are fullscreen without wanting the pointer are
//! named instead.
//!
//! The cost of that choice is that a fullscreen application nobody listed
//! takes the pointer away until the user overrides it. The cost of the other
//! choice is that the feature silently does nothing for half the games on the
//! machine, which is worse: a feature that does nothing reads as broken,
//! while one that does the wrong thing reads as a thing to turn off.

/// Window classes that are fullscreen without wanting the pointer.
///
/// Compared lowercased, so a class KWin reports as `Steam` matches `steam`.
///
/// `steam` is here and `steam_app_*` is not: Big Picture is fullscreen and
/// pointer-driven, while a game launched through it is neither. That pair is
/// the clearest illustration of why the class matters and fullscreen alone
/// does not.
const NOT_GAMES: &[&str] = &[
    // The Steam client itself, including Big Picture.
    "steam",
    "steamwebhelper",
    // Browsers. A fullscreen video is the false positive this list exists
    // for, and it arrives as a fullscreen browser far more often than as a
    // dedicated player.
    "firefox",
    "org.mozilla.firefox",
    "librewolf",
    "chromium",
    "chromium-browser",
    "google-chrome",
    "google-chrome-stable",
    "brave-browser",
    "microsoft-edge",
    "vivaldi-stable",
    // Dedicated players.
    "mpv",
    "vlc",
    "io.github.celluloid_player.celluloid",
    "org.gnome.totem",
    "kodi",
    // Things people put fullscreen to read or talk, not to play.
    //
    // Telegram is here because it happened, not because it was predicted:
    // within five minutes of the watcher running on the Bazzite host, a
    // fullscreen `org.telegram.desktop` was reported and would have had the
    // pointer taken away from it. The list before that had Discord, Slack
    // and Zoom — which is to say it was a guess at this category from one
    // person's habits. Treat every name below as a known case rather than as
    // coverage, and see the module docs for what is meant to make being
    // wrong survivable.
    "com.discordapp.discord",
    "org.telegram.desktop",
    "telegramdesktop",
    "slack",
    "zoom",
    "element",
    "signal",
    "obs",
    "com.obsproject.studio",
    // Terminals.
    "konsole",
    "org.kde.konsole",
    "alacritty",
    "kitty",
    "org.wezfurlong.wezterm",
    "foot",
    // The desktop itself, and Dusk's own window.
    "plasmashell",
    "dusk",
    "sai",
    // Dusk's own stream window, on a machine that is also a client. Seen on
    // the Bazzite host: every stream it watched from Windows was logged as
    // `com.moonlight_stream.Moonlight` taking the pointer.
    "com.moonlight_stream.moonlight",
    "moonlight",
    // Windows, where the name is the program's file name without `.exe`
    // rather than a window class. The same categories as above.
    "explorer",
    "chrome",
    "msedge",
    "brave",
    "vivaldi",
    "opera",
    "discord",
    "telegram",
    "obs64",
    "windowsterminal",
    "powershell",
    "pwsh",
    "cmd",
    "sai-rs",
    "sunshine",
];

/// What the stream should be sending for the pointer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PointerIntent {
    /// The focused window wants relative motion: send it, and take the
    /// pointer away from the desktop.
    Locked,
    /// Nothing is claiming the pointer, so it can stay a pointer.
    Free,
}

/// Whether a class is a Steam game: `steam_app_` and then an id.
///
/// The digits are checked rather than just the prefix so that a window
/// someone names `steam_app_launcher` is not read as a game.
fn is_steam_app(class: &str) -> bool {
    match class.strip_prefix("steam_app_") {
        Some(id) => !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit()),
        None => false,
    }
}

/// What the focused window wants, from its class and whether it is
/// fullscreen.
///
/// `fullscreen` is the gate: a windowed game is sharing the screen with the
/// desktop, and taking the pointer away from the person using it would be
/// worse than a camera that does not turn. It is also the edge worth
/// triggering on, because focus moves between ordinary windows constantly
/// and none of those movements should change anything.
/// Fold a class the way the deny-list is compared: trimmed and lowercased.
fn folded(class: &str) -> String {
    class.trim().to_ascii_lowercase()
}

/// What the focused window wants, with classes the user has ruled out.
///
/// The built-in list is a list of known cases and not coverage -- it was
/// wrong about a fullscreen chat window five minutes into its first real
/// run, and the next gap will be found the same way. So this is the way out
/// that does not need a release: the host's log names the class it decided
/// on, and a class named here is never a game again.
///
/// Consulted before the built-in rule, including before the `steam_app_*`
/// fast path. Someone who writes down a Steam id has said something about
/// that particular game, and an override that loses to a built-in is not an
/// override.
pub fn intent_of_with(
    resource_class: &str,
    fullscreen: bool,
    also_denied: &[String],
) -> PointerIntent {
    if !fullscreen {
        return PointerIntent::Free;
    }

    let class = folded(resource_class);
    if also_denied.iter().any(|denied| folded(denied) == class) {
        return PointerIntent::Free;
    }

    intent_of(resource_class, fullscreen)
}

/// What a Windows host's focused window is doing with the pointer, as
/// Windows reports it.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct WindowsSample {
    /// The focused window's program, as its file name without `.exe`.
    pub program: String,
    /// Whether the focused window covers the whole of its monitor.
    pub fullscreen: bool,
    /// Whether the cursor is confined to less than the whole desktop.
    pub clipped: bool,
    /// Whether the cursor is hidden.
    pub cursor_hidden: bool,
    /// Whether Windows sees a mouse attached at all.
    pub mouse_present: bool,
}

/// What a Windows host's focused window wants.
///
/// Windows can report the signal Wayland hides: whether the cursor has been
/// confined or hidden. A mouselook game does both, so either one, on a
/// fullscreen window, is taken as the game asking for the pointer, ahead of
/// the name-based rule. That includes a browser: a fullscreen browser game
/// that locks the pointer gets it.
///
/// "Hidden" only counts when a mouse is attached. A host streamed to with no
/// mouse of its own, which is most of them, has its cursor hidden all the
/// time, whatever has focus — measured on a Windows 11 host, where the
/// cursor read as hidden with Dusk's own window in front.
///
/// Without either signal, the window gets the same name-based rule as KDE,
/// with the program name standing in for the window class. Names the user
/// has ruled out beat everything, as they do there.
pub fn intent_of_windows(sample: &WindowsSample, also_denied: &[String]) -> PointerIntent {
    if !sample.fullscreen {
        return PointerIntent::Free;
    }
    let program = folded(&sample.program);
    if also_denied.iter().any(|denied| folded(denied) == program) {
        return PointerIntent::Free;
    }
    if sample.clipped || (sample.mouse_present && sample.cursor_hidden) {
        return PointerIntent::Locked;
    }
    intent_of(&sample.program, true)
}

pub fn intent_of(resource_class: &str, fullscreen: bool) -> PointerIntent {
    if !fullscreen {
        return PointerIntent::Free;
    }

    let class = resource_class.trim().to_ascii_lowercase();

    // Checked before the deny-list so that a game whose id collided with a
    // listed name would still be a game. Nothing collides today; the order
    // states the intent rather than relying on that staying true.
    if is_steam_app(&class) {
        return PointerIntent::Locked;
    }

    if NOT_GAMES.contains(&class.as_str()) {
        return PointerIntent::Free;
    }

    PointerIntent::Locked
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The classes below were captured from the Bazzite host on 2026-11-10
    /// rather than invented, so this test fails if the real shapes change.
    #[test]
    fn the_captured_run_classifies_the_way_it_looked() {
        // The game, fullscreen: the one case the whole feature is for.
        assert_eq!(intent_of("steam_app_5149240", true), PointerIntent::Locked);

        // Everything else in that run was focus moving between ordinary
        // windows, and none of it should have changed the pointer.
        for class in ["steam", "sai", "com.discordapp.Discord"] {
            assert_eq!(intent_of(class, false), PointerIntent::Free, "{class}");
        }
    }

    #[test]
    fn fullscreen_is_the_gate() {
        // A windowed game shares the screen with the desktop.
        assert_eq!(intent_of("steam_app_5149240", false), PointerIntent::Free);
        // And an unknown window that is not fullscreen is simply a window.
        assert_eq!(intent_of("some-native-game", false), PointerIntent::Free);
    }

    #[test]
    fn big_picture_is_not_a_game_but_what_it_launches_is() {
        // The pair that shows why fullscreen alone is not enough.
        assert_eq!(intent_of("steam", true), PointerIntent::Free);
        assert_eq!(intent_of("Steam", true), PointerIntent::Free);
        assert_eq!(intent_of("steam_app_12345", true), PointerIntent::Locked);
    }

    #[test]
    fn a_fullscreen_video_keeps_the_pointer() {
        // The false positive the deny-list exists for. Unmeasured on
        // hardware: these are the classes those applications are known to
        // report, not ones observed on the Bazzite host.
        for class in [
            "firefox",
            "Firefox",
            "chromium",
            "mpv",
            "vlc",
            "com.discordapp.Discord",
            "konsole",
        ] {
            assert_eq!(intent_of(class, true), PointerIntent::Free, "{class}");
        }
    }

    #[test]
    fn fullscreen_telegram_does_not_take_the_pointer() {
        // Observed on the Bazzite host on 2026-11-10, five minutes into the
        // watcher's first real run: the deny-list had Discord, Slack and
        // Zoom and not this, so a fullscreen chat window would have had the
        // pointer captured. The regression test is the point, not the name.
        assert_eq!(intent_of("org.telegram.desktop", true), PointerIntent::Free);
        assert_eq!(intent_of("telegramdesktop", true), PointerIntent::Free);
    }

    #[test]
    fn an_unknown_fullscreen_window_is_treated_as_a_game() {
        // Default-allow, so a native or Lutris launch is covered without
        // anyone having to name it first.
        for class in ["factorio", "org.libretro.RetroArch", "hl2_linux", ""] {
            assert_eq!(intent_of(class, true), PointerIntent::Locked, "{class:?}");
        }
    }

    #[test]
    fn steam_app_wants_an_actual_id() {
        assert!(is_steam_app("steam_app_1"));
        assert!(is_steam_app("steam_app_5149240"));
        assert!(!is_steam_app("steam_app_"));
        assert!(!is_steam_app("steam_app_launcher"));
        assert!(!is_steam_app("steam_app_12a"));
        assert!(!is_steam_app("steam"));
        assert!(!is_steam_app(""));
    }

    #[test]
    fn a_class_the_user_ruled_out_is_never_a_game() {
        let denied = vec!["factorio".to_string()];

        // Without the list it is an unknown fullscreen window, so a game.
        assert_eq!(intent_of("factorio", true), PointerIntent::Locked);
        // With it, never.
        assert_eq!(
            intent_of_with("factorio", true, &denied),
            PointerIntent::Free
        );
        // And nothing else is affected.
        assert_eq!(
            intent_of_with("steam_app_1", true, &denied),
            PointerIntent::Locked
        );
    }

    #[test]
    fn the_users_list_beats_the_built_in_fast_path() {
        // Writing down a Steam id is a statement about that game. An
        // override that loses to a built-in is not an override.
        let denied = vec!["steam_app_5149240".to_string()];
        assert_eq!(
            intent_of_with("steam_app_5149240", true, &denied),
            PointerIntent::Free
        );
    }

    #[test]
    fn the_users_list_is_compared_the_way_a_class_is() {
        // Pasted out of a log, so it may carry case or spaces.
        let denied = vec!["  Factorio  ".to_string()];
        assert_eq!(
            intent_of_with("factorio", true, &denied),
            PointerIntent::Free
        );
        assert_eq!(
            intent_of_with("  FACTORIO", true, &denied),
            PointerIntent::Free
        );
    }

    #[test]
    fn an_empty_list_changes_nothing() {
        for (class, fullscreen) in [("steam_app_1", true), ("firefox", true), ("x", false)] {
            assert_eq!(
                intent_of_with(class, fullscreen, &[]),
                intent_of(class, fullscreen),
                "{class}"
            );
        }
    }

    #[test]
    fn whitespace_and_case_do_not_decide_anything() {
        assert_eq!(intent_of("  steam  ", true), PointerIntent::Free);
        assert_eq!(intent_of("KONSOLE", true), PointerIntent::Free);
        assert_eq!(intent_of("  steam_app_99  ", true), PointerIntent::Locked);
    }

    fn sample(program: &str) -> WindowsSample {
        WindowsSample {
            program: program.into(),
            fullscreen: true,
            ..Default::default()
        }
    }

    #[test]
    fn a_windowed_program_on_windows_never_takes_the_pointer() {
        let s = WindowsSample {
            fullscreen: false,
            clipped: true,
            cursor_hidden: true,
            mouse_present: true,
            ..sample("game")
        };
        assert_eq!(intent_of_windows(&s, &[]), PointerIntent::Free);
    }

    #[test]
    fn a_confined_cursor_takes_the_pointer_even_in_a_browser() {
        let s = WindowsSample {
            clipped: true,
            ..sample("chrome")
        };
        assert_eq!(intent_of_windows(&s, &[]), PointerIntent::Locked);
    }

    #[test]
    fn a_hidden_cursor_counts_only_with_a_mouse_attached() {
        // The headless host: no mouse, so the cursor is always hidden, and
        // the desktop must not read as a game.
        let headless = WindowsSample {
            cursor_hidden: true,
            mouse_present: false,
            ..sample("explorer")
        };
        assert_eq!(intent_of_windows(&headless, &[]), PointerIntent::Free);

        let with_mouse = WindowsSample {
            mouse_present: true,
            ..headless
        };
        assert_eq!(intent_of_windows(&with_mouse, &[]), PointerIntent::Locked);
    }

    #[test]
    fn without_a_signal_windows_falls_back_to_the_name_rule() {
        assert_eq!(
            intent_of_windows(&sample("msedge"), &[]),
            PointerIntent::Free
        );
        assert_eq!(
            intent_of_windows(&sample("Explorer"), &[]),
            PointerIntent::Free
        );
        assert_eq!(
            intent_of_windows(&sample("eldenring"), &[]),
            PointerIntent::Locked
        );
    }

    #[test]
    fn a_program_the_user_ruled_out_on_windows_stays_free() {
        let s = WindowsSample {
            clipped: true,
            ..sample("MyGame")
        };
        assert_eq!(
            intent_of_windows(&s, &["mygame".to_string()]),
            PointerIntent::Free
        );
    }
}
