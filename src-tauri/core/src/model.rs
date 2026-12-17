//! The device model the entire UI renders from.
//!
//! Kept in sync by hand with `src/types.ts`. Serde's representation *is* the
//! wire format, so changes here are breaking changes for the frontend.

use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

pub type DeviceId = String;

/// Sunshine's plain-HTTP GameStream port. Unauthenticated; enough for
/// liveness and session state, not for pairing state.
pub const DEFAULT_HTTP_PORT: u16 = 47989;
/// Sunshine's TLS GameStream port. Pairing state requires a client
/// certificate presented here, which Dusk does not own until M2.
pub const DEFAULT_HTTPS_PORT: u16 = 47984;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum Reachability {
    Online { rtt_ms: u32 },
    Offline,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum PairingState {
    Paired,
    NotPaired,
    /// We cannot know without a client certificate. Say so rather than
    /// rendering an unpaired machine as definitively unpaired.
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum Activity {
    Idle,
    Hosting {
        app_id: Option<String>,
        /// Resolved from the host's app list in M2; None until then.
        app_name: Option<String>,
    },
    Unknown,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceSource {
    pub mdns: bool,
    pub manual: bool,
    /// Remembered by moonlight-qt. Says the machine is known, not that it is
    /// reachable — which is the whole reason the source exists.
    pub moonlight: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ServerDetails {
    pub hostname: Option<String>,
    pub mac: Option<String>,
    pub app_version: Option<String>,
    pub local_ip: Option<String>,
}

/// How many probes in a row must miss before an online card goes Offline.
pub const OFFLINE_AFTER_MISSES: u8 = 2;

/// How many probes in a row the pairing port must fail to answer, while the
/// plain port answers, before the card says the host is stuck.
///
/// A host aborts the odd handshake, and one slow answer is nothing; a
/// handshake that cannot complete for twenty seconds while the machine is
/// plainly up is a host that no one can pair with, stream from, or quit.
pub const SECURE_PORT_DOWN_AFTER: u8 = 4;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Device {
    pub id: DeviceId,
    pub name: String,
    /// Every address we know for this machine. A machine on both LAN and VPN
    /// legitimately has more than one.
    pub addresses: Vec<String>,
    /// The address that last answered, and the one we try first.
    pub primary_address: Option<String>,
    pub http_port: u16,
    pub https_port: u16,
    pub source: DeviceSource,
    /// The machine's id on its owner's account, as it told us over the peer
    /// port. `None` when it is not a Dusk, is signed out, or is too old to
    /// answer — all of which mean the same thing to the grid.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub machine_id: Option<String>,
    /// Whether this machine is on *your* account's list.
    ///
    /// The grid's organising idea: your machines are the ones you signed in,
    /// not whatever happens to be advertising on this network. Matched on
    /// [`Device::machine_id`] rather than on a name, because names differ --
    /// this Mac is `Michaels-Mini` on the account and `Michaels-Mac-mini`
    /// over mDNS.
    pub mine: bool,
    pub is_self: bool,
    pub reachability: Reachability,
    pub pairing: PairingState,
    pub activity: Activity,
    pub server: Option<ServerDetails>,
    /// What this host offers to stream. Only populated once we are paired,
    /// because `applist` requires the client certificate.
    pub apps: Vec<crate::applist::HostApp>,
    /// True when *this* Dusk is streaming from the machine right now.
    ///
    /// Distinct from `activity`, which reports what Sunshine says about
    /// itself. A host holds a session open after its client disconnects —
    /// that is GameStream working as designed, not a stream you are in —
    /// so the card has to tell the two apart or it claims you are
    /// streaming when nothing is on screen.
    pub streaming_here: bool,
    /// Whether the stream running here let the pointer out, as that stream
    /// was launched. `None` when nothing is streaming from this machine.
    ///
    /// Separate from the global setting in the snapshot, which is what the
    /// *next* stream will use: the mode is fixed by a launch argument, so
    /// the two differ for the whole of a stream whose setting was changed
    /// under it. See `Running::free_cursor` in the app crate.
    #[serde(default)]
    pub stream_free_cursor: Option<bool>,
    /// The machine answers on its plain port but its pairing port has not
    /// completed a handshake for [`SECURE_PORT_DOWN_AFTER`] probes. That is
    /// the port pairing, launching, resuming and quitting all go through, so
    /// nothing can be done with the machine until its host is restarted.
    /// Seen on a Mac whose host wedged starting a stream with the screen
    /// asleep: the plain port kept answering for a day.
    #[serde(default)]
    pub secure_port_down: bool,
    pub last_seen_ms: Option<u64>,
    /// What the machine's own Dusk said about itself over the peer port.
    /// `None` until it answers, and for a Dusk too old to say.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dusk: Option<DuskInfo>,

    /// A name the user typed. Survives merges so discovery cannot overwrite
    /// the label someone chose. Internal to the backend.
    #[serde(skip)]
    pub custom_name: Option<String>,
    /// Probes in a row that did not reach the machine while it was online.
    /// A card goes Offline only after [`OFFLINE_AFTER_MISSES`] of them, so
    /// one slow answer (a host busy encoding, a Wi-Fi hiccup) does not flap
    /// it. Internal to the backend.
    #[serde(skip)]
    pub misses: u8,
    /// Probes in a row on which the plain port answered and the pairing
    /// port did not. Internal to the backend.
    #[serde(skip)]
    pub secure_misses: u8,
    /// When the machine was last asked who it is, in Unix seconds, so a
    /// machine of yours is asked again now and then for its version.
    /// Internal to the backend.
    #[serde(skip)]
    pub asked_at: Option<u64>,
}

/// Another machine's Dusk, as it describes itself.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DuskInfo {
    pub version: String,
    /// It can update itself with nobody at it, when another of the
    /// account's machines asks.
    pub remote_update: bool,
}

impl Device {
    pub fn new(id: DeviceId, name: String) -> Self {
        Self {
            id,
            name,
            addresses: Vec::new(),
            primary_address: None,
            http_port: DEFAULT_HTTP_PORT,
            https_port: DEFAULT_HTTPS_PORT,
            source: DeviceSource::default(),
            machine_id: None,
            mine: false,
            is_self: false,
            reachability: Reachability::Unknown,
            pairing: PairingState::Unknown,
            activity: Activity::Unknown,
            server: None,
            apps: Vec::new(),
            streaming_here: false,
            stream_free_cursor: None,
            secure_port_down: false,
            last_seen_ms: None,
            dusk: None,
            custom_name: None,
            misses: 0,
            secure_misses: 0,
            asked_at: None,
        }
    }

    pub fn add_address(&mut self, address: &str) {
        if !self.addresses.iter().any(|a| a == address) {
            self.addresses.push(address.to_string());
        }
        if self.primary_address.is_none() {
            self.primary_address = Some(address.to_string());
        }
    }

    /// Addresses ordered so the one that last answered is tried first.
    pub fn probe_order(&self) -> Vec<String> {
        let mut seen = BTreeSet::new();
        let mut out = Vec::new();
        for addr in self.primary_address.iter().chain(self.addresses.iter()) {
            if seen.insert(addr.clone()) {
                out.push(addr.clone());
            }
        }
        out
    }
}

// --------------------------------------------------------------------- host

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HostPlatform {
    Windows,
    Linux,
    Macos,
    Mock,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SupportTier {
    Supported,
    Experimental,
    Unsupported,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostCapabilities {
    /// Sunshine's own support tier for hosting on this platform, not ours.
    pub support_tier: SupportTier,
    /// Whether this platform can give a stream a screen the size of the
    /// device watching, by any means. Deliberately not named for the
    /// mechanism: Windows streams a virtual display and Linux changes the
    /// real output's mode, and the setting is one setting either way. Which
    /// mechanism, and whether it is ready to use, is
    /// [`Snapshot::virtual_screen_mechanism`].
    pub sized_screen: bool,
    pub gamepad_input: bool,
    pub system_audio: bool,
    /// False where the OS requires a manual permission grant no installer can
    /// script, which on macOS is Screen Recording and Accessibility.
    pub automated_setup: bool,
    pub caveats: Vec<String>,
}

/// Who installed the host Dusk is driving.
///
/// Dusk deliberately leaves an existing service alone — it may be the
/// person's own, and overwriting it would discard what is in it. That is the
/// right call and it stays. What was missing is saying so: a Dusk that
/// quietly drives someone else's Sunshine presents its age and its quirks as
/// Dusk's own behaviour. Measured twice now, on a Mac deferring to a
/// standalone 2026.516 and on Bazzite deferring to the image's, both times
/// costing an afternoon to the same confusion.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HostProvenance {
    /// The service Dusk registered, recognised by what Dusk wrote into it.
    Dusk,
    /// Someone else's: the distribution's, a package manager's, or installed
    /// by hand before Dusk arrived.
    Foreign,
    /// Dusk cannot tell on this platform.
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum HostStatus {
    NotInstalled,
    Installed {
        version: Option<String>,
        running: bool,
        /// Defaulted so a snapshot persisted by an older Dusk still reads.
        #[serde(default = "unknown_provenance")]
        provenance: HostProvenance,
    },
    Unknown {
        reason: String,
    },
}

fn unknown_provenance() -> HostProvenance {
    HostProvenance::Unknown
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostState {
    pub platform: HostPlatform,
    pub capabilities: HostCapabilities,
    pub status: HostStatus,
}

/// The single payload pushed to the frontend on every state change.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    pub devices: Vec<Device>,
    pub host: HostState,
    pub discovering: bool,
    /// False when moonlight-qt is not installed. Nothing on the client side
    /// works without it, so the UI says so rather than offering buttons that
    /// can only fail.
    pub moonlight_available: bool,
    /// Whether the client Dusk found carries the in-stream overlay — the
    /// floating handle that ends a session or changes quality without
    /// leaving the stream.
    ///
    /// Only Dusk's fork has it, and a stock Moonlight streams perfectly well
    /// without one, so its absence looks exactly like a bug unless the UI
    /// says which client it got. `None` when the binary was pointed at by
    /// hand and Dusk cannot tell.
    pub overlay_available: Option<bool>,
    /// Whether Dusk holds this machine's Sunshine sign-in. Everything on the
    /// host side beyond start/stop needs it.
    ///
    /// `None` until the keystore has answered, which is deliberately not
    /// waited for: reading it can put a system password prompt on screen, and
    /// the grid must draw either way. The UI says "checking" rather than
    /// showing a sign-in form to someone who is already signed in.
    pub host_signed_in: Option<bool>,
    /// False when the sign-in is only held for this run because the OS
    /// keystore was unavailable. The UI says so rather than letting someone
    /// believe it was saved.
    pub host_credentials_persistent: bool,
    /// Whether machines outside this one's GitHub account may pair with it.
    /// See [`crate::store::Store::allow_other_devices`].
    pub allow_other_devices: bool,
    /// How big a stream from this machine asks to be.
    pub resolution: crate::store::Resolution,
    /// Kbps, or `None` for the client's own choice.
    pub bitrate_kbps: Option<u32>,
    /// Frames a second, or `None` for the client's own default.
    pub fps: Option<u32>,
    pub codec: crate::store::Codec,
    /// Whether the pointer may leave a stream rather than being held inside
    /// it. See [`crate::store::Store::free_cursor`].
    pub free_cursor: bool,
    /// Whether a stream follows what the host's focused window is doing with
    /// the pointer. See [`crate::store::Store::follow_host_pointer`].
    pub follow_host_pointer: bool,
    /// Window classes this machine never treats as a game.
    /// See [`crate::store::Store::pointer_not_games`].
    pub pointer_not_games: Vec<String>,
    /// Whether a stream also plays its sound on the host's own speakers.
    /// See [`crate::store::Store::host_audio`].
    pub host_audio: bool,
    /// Whether Super and the shortcuts built on it go to the machine being
    /// streamed. See [`crate::store::Store::system_keys`].
    pub system_keys: bool,
    /// Per-machine overrides over the four settings above, keyed by device id.
    /// A machine absent here streams at the globals; the drawer reads its
    /// entry to show what a particular machine is set to.
    pub device_streams: std::collections::HashMap<String, crate::store::DeviceStream>,
    /// Whether streams from here are given a screen the size of the device
    /// watching, and by what means this machine could do it.
    pub virtual_screen: bool,
    pub virtual_screen_mechanism: ScreenMechanism,
    /// Whether text copied during a stream is shared with the other machine.
    pub clipboard_sharing: bool,
    /// Whether Dusk updates itself while nobody is streaming either way.
    pub auto_update: bool,
    /// Whether this copy can update with nobody at it at all: a `.deb`
    /// needs an administrator password, and a debug build never updates.
    pub auto_update_possible: bool,
    /// Hosting owes a restart to load a change to its paired machines, and
    /// why it has not happened yet, in words for the window. `None` when
    /// nothing is owed. Until it happens, a machine that paired with this
    /// one by account is told to try again in a minute, so this is the one
    /// place that says what is really going on.
    pub host_restart: Option<String>,
}

/// How a machine can give a stream a screen the size of the device watching.
///
/// The frontend needs this and not just a yes-or-no, because what it has to
/// say about the setting differs: a virtual display leaves the host's own
/// monitors alone and switches them off, where resizing the real output
/// changes what the person sitting at the host sees.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ScreenMechanism {
    /// It cannot: no virtual display installed, or no output to resize.
    None,
    /// A virtual display of its own, streamed instead of the real monitors.
    VirtualDisplay,
    /// The mode of the output the host is really using.
    HostOutput,
}
