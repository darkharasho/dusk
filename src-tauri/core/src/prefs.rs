//! The startup choices Dusk keeps itself.
//!
//! Only the stored pair lives here. Whether Dusk opens at sign-in is *not*
//! stored: the OS entry (a launch agent, a Run key, an autostart file) is the
//! truth and is read back each time, which is host-side and stays in
//! `startup` in the app crate. These two are here because `Store` persists
//! them, and `Store` has to load on a platform with no tray and no sign-in
//! entry at all.

use serde::{Deserialize, Serialize};

/// The two startup choices Dusk keeps itself.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Prefs {
    /// Opened at sign-in, go straight to the tray instead of showing the
    /// window.
    pub start_in_background: bool,
    /// Closing the window hides it and leaves Dusk in the tray, rather than
    /// quitting.
    pub close_to_tray: bool,
}

impl Default for Prefs {
    fn default() -> Self {
        Self {
            start_in_background: true,
            close_to_tray: true,
        }
    }
}
