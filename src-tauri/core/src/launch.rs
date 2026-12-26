//! Starting a session on a host, and ending one.
//!
//! GameStream's `/launch`, `/resume` and `/cancel` — the three requests that
//! stand between "this device is paired" and "there is a stream to decode".
//! The decoding itself is not here and never will be: that is
//! moonlight-common-c's job, and all it wants from this module is the handful
//! of facts it cannot discover for itself — the RTSP session URL the host
//! just minted, which `appversion` it speaks, and the AES key the session's
//! input is encrypted with.
//!
//! # Why this is in core rather than in the client
//!
//! moonlight-ios builds these requests itself, in `HttpManager`, against its
//! own certificate store. Dusk's certificate is not there — it is in the
//! Keychain, by way of `DuskKit`, and the host's certificate is in
//! `PairedHosts` beside it. Rebuilding the request here means the session is
//! started by the same identity and against the same pinned certificate that
//! every probe and every pairing already uses, instead of by a second client
//! with a store of its own. It also makes the two things most easily got
//! wrong — the query string and what the host's answer means — ordinary
//! Rust with ordinary tests, rather than Objective-C that cannot be run
//! without a host.
//!
//! # What is deliberately not decided here
//!
//! The resolution, the frame rate and the bitrate. A host answers
//! [`crate::peer::display_size`] with what it can stream at, and the client
//! knows its own panel; both of those belong to the caller. This module takes
//! the numbers it is given and tells the host about them.

use std::time::Duration;

use serde::{Deserialize, Serialize};

use crate::hex::hex;
use crate::identity::ClientIdentity;
use crate::serverinfo::{self, ServerInfo, STATUS_OK, STATUS_UNAUTHORIZED};

/// How long to wait for `/launch`.
///
/// Not a network timeout: the request does not return until the host has
/// started the app and brought up its encoder, which on a machine that has
/// to switch display modes first is seconds rather than milliseconds. The
/// probe timeout — 1.5s — would abandon every launch that worked.
const LAUNCH_TIMEOUT: Duration = Duration::from_secs(30);

/// How long to wait for `/cancel`.
///
/// Shorter than a launch and for the opposite reason: nobody is waiting on
/// the answer. The session is over on this device the moment the view is
/// dismissed, and a host that will not say so should not hold the dismissal
/// up.
const CANCEL_TIMEOUT: Duration = Duration::from_secs(10);

/// Stereo, which is the only thing a phone's speakers can do anything with.
///
/// `MAKE_AUDIO_CONFIGURATION(2, 0x3)` from `Limelight.h`, restated rather
/// than read across the bridge because the host has to be told it in the
/// launch query — before any of moonlight-common-c is running.
pub const AUDIO_CONFIGURATION_STEREO: u32 = (0x3 << 16) | (2 << 8) | 0xCA;

/// The `surroundAudioInfo` the launch query carries, for an audio
/// configuration.
///
/// `SURROUNDAUDIOINFO_FROM_AUDIO_CONFIGURATION` from `Limelight.h`: the
/// channel mask in the high half, the channel count in the low.
pub fn surround_audio_info(audio_configuration: u32) -> u32 {
    let mask = (audio_configuration >> 16) & 0xFFFF;
    let count = (audio_configuration >> 8) & 0xFF;
    (mask << 16) | count
}

/// What the caller wants streamed, and what it is streaming as.
///
/// Deserialised straight from the bridge, so the field names are the ones
/// Swift writes. Nothing here is a secret except `ri_key`, which is minted
/// per session by [`begin`] and never comes from the caller.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamRequest {
    pub address: String,
    #[serde(default = "default_https_port")]
    pub https_port: u16,
    /// This device's identity. The pairing is bound to exactly these bytes.
    pub cert_pem: String,
    pub key_pem: String,
    /// The id the host filed this device's pairing under. Every request
    /// about that pairing has to carry the same one.
    pub unique_id: String,
    /// The certificate the host presented when it paired, so the session is
    /// started against the machine that was paired with rather than whatever
    /// answers at that address now. Omitted only by a caller that has none,
    /// which is a caller that cannot have paired.
    #[serde(default)]
    pub server_cert_pem: Option<String>,
    /// Which app to launch, as the host's own id for it.
    ///
    /// Empty means "the desktop", and [`begin`] reads the host's app list to
    /// find out which id that is. Resolved here rather than by the caller
    /// because the id is not stable between hosts — Sunshine's Desktop entry
    /// is a different number on every machine — and a caller that cached one
    /// would launch Steam on somebody's tower.
    #[serde(default)]
    pub app_id: String,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    /// Whether the host may change its display to suit the stream.
    ///
    /// GameStream calls it "optimize game settings" and a game client reads
    /// it that way. Sunshine does not: this is the flag it checks before it
    /// will resize the display it is capturing. A Windows host sent it as 0
    /// logged `"Optimize game settings" is not set in the client!
    /// Resolution will not be changed`, left its virtual display at 800x600,
    /// and padded that into the stream — which for a client whose whole
    /// point is a screen the shape of its own panel is the feature missing
    /// rather than a setting unset.
    #[serde(default)]
    pub sops: bool,
    /// Whether the host plays the session's sound on its own speakers too.
    #[serde(default)]
    pub play_audio_on_host: bool,
    #[serde(default = "default_audio_configuration")]
    pub audio_configuration: u32,
    /// Whatever moonlight-common-c wants appended to the query, read from
    /// `LiGetLaunchUrlQueryParameters()` by the caller.
    ///
    /// Passed in rather than restated here so the two cannot drift: the
    /// value says which version of the protocol the library in this build
    /// speaks, and a stale copy of it would have the host encrypt a stream
    /// this client cannot read.
    #[serde(default)]
    pub extra_query: String,
}

fn default_https_port() -> u16 {
    47984
}

fn default_audio_configuration() -> u32 {
    AUDIO_CONFIGURATION_STEREO
}

/// Everything moonlight-common-c needs that only the host could say.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamSession {
    /// Whether the app was started or an existing session was rejoined.
    /// Worth reporting: resuming leaves whatever is on the host's screen
    /// alone, and a client that thinks it launched would expect a fresh
    /// desktop.
    pub resumed: bool,
    /// `sessionUrl0` from the answer, which is where RTSP is to be spoken.
    /// Absent on a host old enough not to send one, which the library
    /// handles by guessing — so it is an option rather than an error.
    pub rtsp_session_url: Option<String>,
    /// The host's `appversion`. The library branches on it, so it is passed
    /// through verbatim rather than interpreted.
    pub app_version: String,
    pub gfe_version: Option<String>,
    pub server_codec_mode_support: i32,
    /// The AES-128 key this session's input is encrypted with, as hex.
    ///
    /// Minted here, per session, and told to the host in the launch query.
    /// It is a secret: it goes to the decoder and nowhere else, and nothing
    /// in Dusk logs it.
    pub ri_key: String,
    pub ri_key_id: i32,
    /// What was actually asked for, so the caller does not have to keep it
    /// and the two cannot disagree.
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub audio_configuration: u32,
}

/// The queries. Pure, because they are the half most easily got wrong and
/// the half a test can check without a host.
pub mod query {
    use super::*;

    /// The `/launch` or `/resume` query, minus the scheme and host.
    ///
    /// Mirrors `HttpManager.newLaunchOrResumeRequest` in moonlight-ios. The
    /// parameters a desktop client has no use for — the HDR capability
    /// block, the gamepad maps — are sent as the values that mean "none"
    /// rather than left out: GFE treats a missing parameter and a zero
    /// differently in places, and this is not the place to find out which.
    pub fn launch_or_resume(
        verb: &str,
        unique_id: &str,
        req: &StreamRequest,
        ri_key: &str,
        ri_key_id: i32,
        app_version: &str,
    ) -> String {
        format!(
            "/{verb}?uniqueid={unique_id}&appid={app}&mode={w}x{h}x{fps}\
             &additionalStates=1&sops={sops}&rikey={ri_key}&rikeyid={ri_key_id}\
             &localAudioPlayMode={local_audio}&surroundAudioInfo={surround}\
             &remoteControllersBitmap=0&gcmap=0&gcpersist=1{extra}",
            verb = verb,
            unique_id = unique_id,
            app = req.app_id,
            w = req.width,
            h = req.height,
            fps = fps_for(req.fps, app_version),
            sops = u8::from(req.sops),
            ri_key = ri_key,
            ri_key_id = ri_key_id,
            local_audio = u8::from(req.play_audio_on_host),
            surround = surround_audio_info(req.audio_configuration),
            extra = req.extra_query,
        )
    }

    /// The frame rate to *ask* for, which is not always the one wanted.
    ///
    /// Lifted from moonlight-ios, comment and all, because it is a fact
    /// about GFE rather than a choice: asking for more than 60 makes SOPS
    /// fall back to 720p60, so GFE is asked for 0 instead and told the real
    /// rate over RTSP. Sunshine — which identifies itself with a negative
    /// last component in `appversion`, `7.1.431.-1` — does not need the
    /// dodge and is told the truth.
    pub fn fps_for(fps: u32, app_version: &str) -> u32 {
        if fps > 60 && !app_version.contains(".-") {
            0
        } else {
            fps
        }
    }

    /// The `/cancel` query. One parameter, and the only thing that ends a
    /// session from this end.
    pub fn cancel(unique_id: &str) -> String {
        format!("/cancel?uniqueid={unique_id}")
    }
}

/// How a launch failed, in the words to put in front of someone.
///
/// Written out rather than derived: `dusk-core` carries no `thiserror`, and
/// [`crate::serverinfo::QueryError`] beside it is hand-written for the same
/// reason.
#[derive(Debug)]
pub enum LaunchError {
    /// The host could not be reached, or the certificate did not match.
    Unreachable(String),
    /// The host took the request and never answered it.
    ///
    /// Its own variant because of a measured bug on a macOS host. Asking a
    /// sleeping Mac what size it will stream at wakes its display; the
    /// `/launch` that follows a second later leaves Sunshine's HTTPS thread
    /// blocked in `probe_encoders()` waiting for a first frame from a screen
    /// that is still coming up, and the request never returns. Its watchdog
    /// restarts hosting a minute or two later and the next launch works.
    ///
    /// A fixed delay is not the fix — the same hang was seen with six
    /// seconds between the two — so the client has to recognise this shape
    /// and keep trying. Telling it apart from a refusal is the whole of what
    /// this variant is for; the string is the underlying detail, for a log
    /// rather than for a person.
    TimedOut(String),
    /// The host answered and said no.
    Refused(String),
    /// The host does not know this device. Not worth a "try again": it needs
    /// pairing, which is a different screen.
    NotPaired,
    /// Something was wrong with what the caller asked for.
    Rejected(String),
}

impl std::fmt::Display for LaunchError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            LaunchError::Unreachable(text)
            | LaunchError::Refused(text)
            | LaunchError::Rejected(text) => f.write_str(text),
            LaunchError::TimedOut(_) => f.write_str(
                "This machine took the request to start a stream and never answered it.",
            ),
            LaunchError::NotPaired => {
                f.write_str("This machine no longer recognises this device. Pair with it again.")
            }
        }
    }
}

impl std::error::Error for LaunchError {}

/// Start — or rejoin — a session on a host.
///
/// Asks `serverinfo` first, because three of the four things the request
/// needs come from it: whether this device is still paired, which
/// `appversion` to shape the query for, and whether the host is already
/// streaming, which decides `/launch` against `/resume`.
///
/// Rejoining matters more than it looks. A host that is already streaming
/// refuses `/launch` outright, and the session it is already running may well
/// be this device's own from before the app was backgrounded. Resuming it is
/// what makes coming back to a stream work at all.
pub async fn begin(req: &StreamRequest) -> Result<StreamSession, LaunchError> {
    let identity = ClientIdentity::from_parts(
        req.cert_pem.clone().into_bytes(),
        req.key_pem.clone().into_bytes(),
    )
    .ok_or_else(|| {
        LaunchError::Rejected("This device's stored identity is not usable.".to_string())
    })?;

    let client = crate::tls::tls_client_pinned(&identity, req.server_cert_pem.as_deref())
        .ok_or_else(|| {
            LaunchError::Rejected("Dusk could not use this device's identity.".to_string())
        })?;

    let info = serverinfo::query_https(&client, &req.address, req.https_port)
        .await
        .map_err(|err| LaunchError::Unreachable(err.to_string()))?;

    if info.status_code == STATUS_UNAUTHORIZED {
        return Err(LaunchError::NotPaired);
    }
    if info.status_code != STATUS_OK {
        return Err(refusal(info.status_code, None));
    }
    if info.pairing() != crate::model::PairingState::Paired {
        return Err(LaunchError::NotPaired);
    }

    let app_version = field(&info, "appversion").ok_or_else(|| {
        LaunchError::Refused("This machine did not say which version it is.".to_string())
    })?;
    let resume = busy(&info);

    // Which id the desktop is, if the caller did not say. Skipped when
    // resuming: the host is already running something and `/resume` does not
    // take an app, so asking would cost a round trip to answer a question
    // nobody is about to use.
    let app_id = if req.app_id.is_empty() && !resume {
        let apps = crate::applist::query(&client, &req.address, req.https_port)
            .await
            .map_err(LaunchError::Refused)?;
        desktop_app(&apps)
            .map(|app| app.id.clone())
            .ok_or_else(|| {
                LaunchError::Refused(
                    "This machine has nothing to stream. Add a Desktop entry to it.".to_string(),
                )
            })?
    } else {
        req.app_id.clone()
    };

    let ri_key = mint_ri_key()?;
    let ri_key_id = mint_ri_key_id()?;

    let verb = if resume { "resume" } else { "launch" };
    let asked = StreamRequest {
        app_id: app_id.clone(),
        ..req.clone()
    };
    let path = query::launch_or_resume(
        verb,
        &req.unique_id,
        &asked,
        &ri_key,
        ri_key_id,
        &app_version,
    );
    let authority = serverinfo::with_port(&req.address, req.https_port);
    let url = format!("https://{authority}{path}");

    let body = client
        .get(&url)
        .timeout(LAUNCH_TIMEOUT)
        .send()
        .await
        .map_err(|err| launch_failure(&err))?
        .text()
        .await
        .map_err(|err| launch_failure(&err))?;

    let reply = read_reply(&body, resume)?;

    Ok(StreamSession {
        resumed: resume,
        rtsp_session_url: reply,
        app_version,
        gfe_version: field(&info, "gfeversion"),
        server_codec_mode_support: field(&info, "servercodecmodesupport")
            .and_then(|v| v.trim().parse().ok())
            .unwrap_or(0),
        ri_key,
        ri_key_id,
        width: req.width,
        height: req.height,
        fps: req.fps,
        audio_configuration: req.audio_configuration,
    })
}

/// Tell the host the session is over.
///
/// **Not best effort any more, and the reason is a measured failure.** A
/// phone left a session on a Windows host and the host kept it open —
/// `SERVER_BUSY` — so Sunshine never restored the displays it had changed,
/// and the real monitor stayed off. A session a client started and did not
/// close is not a tidiness problem; it is somebody's monitor.
///
/// So the answer is read rather than discarded. The host says both whether
/// the request was allowed at all and, separately, whether it actually
/// closed anything, and a caller that ignores the second cannot tell a
/// cancel that worked from one that was refused.
pub async fn cancel(req: &StreamRequest) -> Result<(), LaunchError> {
    let identity = ClientIdentity::from_parts(
        req.cert_pem.clone().into_bytes(),
        req.key_pem.clone().into_bytes(),
    )
    .ok_or_else(|| {
        LaunchError::Rejected("This device's stored identity is not usable.".to_string())
    })?;
    let client = crate::tls::tls_client_pinned(&identity, req.server_cert_pem.as_deref())
        .ok_or_else(|| {
            LaunchError::Rejected("Dusk could not use this device's identity.".to_string())
        })?;

    let authority = serverinfo::with_port(&req.address, req.https_port);
    let url = format!("https://{authority}{}", query::cancel(&req.unique_id));
    let body = client
        .get(&url)
        .timeout(CANCEL_TIMEOUT)
        .send()
        .await
        .map_err(|err| launch_failure(&err))?
        .text()
        .await
        .map_err(|err| launch_failure(&err))?;
    read_cancel(&body)
}

/// What a `/cancel` answer means.
///
/// Two separate questions and the status code only answers the first. A host
/// that will not take the request at all says so in `status_code`; one that
/// took it and closed nothing says `<cancel>0</cancel>` with a status of
/// 200. Reading only the status is how a refusal reads as success.
///
/// A host that sends no `<cancel>` at all is taken at its word — that is
/// what moonlight-qt does, and GFE-era hosts do not always send one. Only an
/// explicit zero is a refusal.
///
/// Pure, so the shapes a host really produces can be tested without one.
pub fn read_cancel(xml: &str) -> Result<(), LaunchError> {
    let info = ServerInfo::from_xml(xml, true, 0)
        .map_err(|err| LaunchError::Refused(format!("This machine answered oddly: {err}")))?;

    if info.status_code == STATUS_UNAUTHORIZED {
        return Err(LaunchError::NotPaired);
    }
    if info.status_code != STATUS_OK {
        return Err(cancel_refusal(
            info.status_code,
            serverinfo::refusal_message(xml),
        ));
    }
    match field(&info, "cancel").as_deref().map(str::trim) {
        Some("0") => Err(cancel_refusal(
            info.status_code,
            serverinfo::refusal_message(xml),
        )),
        _ => Ok(()),
    }
}

fn cancel_refusal(status: u16, why: Option<String>) -> LaunchError {
    LaunchError::Refused(match why {
        Some(why) => format!("This machine would not close the session: {why}"),
        None => format!("This machine would not close the session: status {status}."),
    })
}

// ------------------------------------------------------------ which app

/// Which of a host's apps is its desktop.
///
/// Sunshine ships a `Desktop` entry and gives it a different numeric id on
/// every machine, so the name is the only thing that travels. Matched
/// loosely — `Desktop`, `desktop`, `Remote Desktop` — because people rename
/// it, and falling back to the first app rather than to nothing because a
/// host with one entry that is not called Desktop still has exactly one
/// thing worth streaming.
///
/// Pure, so the matching can be tested against the lists real hosts answer
/// with rather than against one made up here.
pub fn desktop_app(apps: &[crate::applist::HostApp]) -> Option<&crate::applist::HostApp> {
    apps.iter()
        .find(|app| app.name.eq_ignore_ascii_case("desktop"))
        .or_else(|| {
            apps.iter()
                .find(|app| app.name.to_ascii_lowercase().contains("desktop"))
        })
        .or_else(|| apps.first())
}

// --------------------------------------------------------------- the answer

/// What a `/launch` or `/resume` answer means.
///
/// The status code is not enough on its own: a host that refuses to launch
/// still answers 200 with `<gamesession>0</gamesession>`, which is why
/// moonlight-ios checks both and why this does too. Pure, so the shapes a
/// host really produces can be tested without one.
pub fn read_reply(xml: &str, resume: bool) -> Result<Option<String>, LaunchError> {
    let info = ServerInfo::from_xml(xml, true, 0)
        .map_err(|err| LaunchError::Refused(format!("This machine answered oddly: {err}")))?;

    if info.status_code == STATUS_UNAUTHORIZED {
        return Err(LaunchError::NotPaired);
    }
    if info.status_code != STATUS_OK {
        return Err(refusal(info.status_code, serverinfo::refusal_message(xml)));
    }

    // `gamesession` for a launch, `resume` for a resume. Either absent or
    // zero is a refusal the host chose not to explain.
    let key = if resume { "resume" } else { "gamesession" };
    match field(&info, key).as_deref().map(str::trim) {
        Some(value) if value != "0" && !value.is_empty() => {}
        _ => {
            return Err(LaunchError::Refused(
                "This machine would not start a stream.".to_string(),
            ))
        }
    }

    Ok(field(&info, "sessionurl0").filter(|url| !url.trim().is_empty()))
}

/// Whether a launch that produced no answer timed out or never connected.
///
/// The distinction is the whole of [`LaunchError::TimedOut`]: a host that
/// accepted the request and went quiet is one worth waiting for, and a host
/// that refused the connection is only worth waiting for if it had already
/// gone quiet once — which is the client's rule, not this one's.
///
/// `is_timeout` alone is not enough. reqwest reports the deadline it was
/// given that way, but the same give-up can arrive from the layer below as
/// an `io::Error` of kind `TimedOut`, and reading only the top of the chain
/// files that as unreachable.
pub fn launch_failure(err: &reqwest::Error) -> LaunchError {
    let text = serverinfo::describe(err);
    // Connected, and then cut off with no answer: a Mac host that froze on
    // the launch is restarted by its own Dusk, sometimes before this side's
    // deadline, and that is the same host worth waiting for.
    let cut_off = !err.is_connect() && (err.is_request() || err.is_body());
    if timed_out(err) || cut_off {
        LaunchError::TimedOut(text)
    } else {
        LaunchError::Unreachable(text)
    }
}

fn timed_out(err: &reqwest::Error) -> bool {
    if err.is_timeout() {
        return true;
    }
    let mut source: Option<&(dyn std::error::Error + 'static)> = std::error::Error::source(err);
    while let Some(cause) = source {
        if let Some(io) = cause.downcast_ref::<std::io::Error>() {
            if io.kind() == std::io::ErrorKind::TimedOut {
                return true;
            }
        }
        source = cause.source();
    }
    false
}

/// A refusal, with the host's own reason when it gave one.
///
/// "Is a display connected and turned on?" can be acted on; "status 503"
/// cannot, so the number is only what is left when there are no words.
fn refusal(status: u16, why: Option<String>) -> LaunchError {
    LaunchError::Refused(match why {
        Some(why) => format!("This machine would not start a stream: {why}"),
        None => format!("This machine would not start a stream: status {status}."),
    })
}

/// Whether the host is already streaming to somebody.
///
/// `state` ends `_SERVER_BUSY` when it is — the same test
/// [`crate::serverinfo::ServerInfo::activity`] makes, repeated here because
/// what follows from it is different: there it decides what a card says, and
/// here it decides which of two requests to send.
fn busy(info: &ServerInfo) -> bool {
    field(info, "state")
        .map(|s| s.to_ascii_uppercase().ends_with("_BUSY"))
        .unwrap_or(false)
}

fn field(info: &ServerInfo, key: &str) -> Option<String> {
    info.fields
        .get(key)
        .map(String::as_str)
        .filter(|v| !v.is_empty())
        .map(str::to_string)
}

// ----------------------------------------------------------------- the key

/// The session's input key: sixteen random bytes, as hex.
fn mint_ri_key() -> Result<String, LaunchError> {
    let mut key = [0u8; 16];
    getrandom::getrandom(&mut key)
        .map_err(|err| LaunchError::Rejected(format!("no randomness for a session key: {err}")))?;
    Ok(hex(&key))
}

/// The key's id, which becomes the AES IV.
///
/// moonlight-ios uses `arc4random()`, an unsigned 32-bit value, and puts it
/// in an `int`. The sign does not matter — both ends treat it as four bytes
/// big-endian — but it does have to survive JSON, so it is minted inside the
/// range the bridge can carry rather than cast after the fact.
fn mint_ri_key_id() -> Result<i32, LaunchError> {
    let mut bytes = [0u8; 4];
    getrandom::getrandom(&mut bytes)
        .map_err(|err| LaunchError::Rejected(format!("no randomness for a session key: {err}")))?;
    Ok(i32::from_be_bytes(bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request() -> StreamRequest {
        StreamRequest {
            address: "192.168.1.50".into(),
            https_port: 47984,
            cert_pem: String::new(),
            key_pem: String::new(),
            unique_id: "0123456789ABCDEF".into(),
            server_cert_pem: None,
            app_id: "881448767".into(),
            width: 2388,
            height: 1668,
            fps: 60,
            sops: true,
            play_audio_on_host: false,
            audio_configuration: AUDIO_CONFIGURATION_STEREO,
            extra_query: "&corever=1".into(),
        }
    }

    #[test]
    fn a_refusal_keeps_the_hosts_own_reason() {
        let xml = r#"<root status_code="503" status_message="Is a display connected &amp; turned on?"><gamesession>0</gamesession></root>"#;
        let err = read_reply(xml, false).expect_err("a refusal");
        assert!(err
            .to_string()
            .contains("Is a display connected & turned on?"));
    }

    #[test]
    fn a_refusal_with_no_reason_still_says_something() {
        let err = read_reply(r#"<root status_code="503"/>"#, false).expect_err("a refusal");
        assert!(err.to_string().contains("503"));
    }

    #[test]
    fn a_launch_names_the_app_the_mode_and_the_session_key() {
        let q = query::launch_or_resume(
            "launch",
            "0123456789ABCDEF",
            &request(),
            "00112233445566778899aabbccddeeff",
            7,
            "7.1.431.-1",
        );
        assert!(q.starts_with("/launch?uniqueid=0123456789ABCDEF"));
        assert!(q.contains("&appid=881448767"));
        assert!(q.contains("&mode=2388x1668x60"));
        assert!(q.contains("&rikey=00112233445566778899aabbccddeeff"));
        assert!(q.contains("&rikeyid=7"));
        // 1, not 0: this is what asks a Sunshine host to resize the display
        // it is capturing, and a 0 here is a stream padded into 800x600.
        assert!(q.contains("&sops=1"));
        assert!(q.contains("&localAudioPlayMode=0"));
        // Stereo: two channels, mask 0x3.
        assert!(q.contains("&surroundAudioInfo=196610"));
        // Whatever the library asked to have appended, appended.
        assert!(q.ends_with("&corever=1"));
    }

    #[test]
    fn a_resume_is_the_same_query_under_a_different_verb() {
        let launch = query::launch_or_resume("launch", "ID", &request(), "key", 1, "7.1.431.-1");
        let resume = query::launch_or_resume("resume", "ID", &request(), "key", 1, "7.1.431.-1");
        assert_eq!(launch.replacen("/launch?", "/resume?", 1), resume);
    }

    #[test]
    fn asking_gfe_for_more_than_sixty_asks_for_nothing_instead() {
        // GFE drops SOPS to 720p60 if it is told a rate above 60, so it is
        // told 0 and the real rate goes over RTSP.
        assert_eq!(query::fps_for(120, "7.1.431.0"), 0);
        assert_eq!(query::fps_for(60, "7.1.431.0"), 60);
        // Sunshine says so with a negative last component and is told the
        // truth. Getting this backwards caps a 120Hz panel at 60.
        assert_eq!(query::fps_for(120, "7.1.431.-1"), 120);
    }

    #[test]
    fn stereo_is_two_channels_with_both_of_them_named() {
        assert_eq!(
            surround_audio_info(AUDIO_CONFIGURATION_STEREO),
            0x3 << 16 | 2
        );
    }

    #[test]
    fn a_launch_that_worked_carries_the_session_url() {
        let xml = r#"<?xml version="1.0"?>
<root status_code="200">
  <gamesession>1</gamesession>
  <sessionUrl0>rtsp://192.168.1.50:48010</sessionUrl0>
</root>"#;
        assert_eq!(
            read_reply(xml, false).expect("launched"),
            Some("rtsp://192.168.1.50:48010".to_string())
        );
    }

    #[test]
    fn a_resume_is_read_from_its_own_field() {
        let xml = r#"<root status_code="200"><resume>1</resume><sessionUrl0>rtsp://h:48010</sessionUrl0></root>"#;
        assert_eq!(
            read_reply(xml, true).expect("resumed"),
            Some("rtsp://h:48010".to_string())
        );
        // The launch field is not the resume field: reading the wrong one
        // reports every resume as a refusal.
        assert!(read_reply(xml, false).is_err());
    }

    #[test]
    fn a_refusal_is_a_zero_rather_than_a_status() {
        // The shape that costs the most time if it is not handled: HTTP 200,
        // application status 200, and a flat no.
        let xml = r#"<root status_code="200"><gamesession>0</gamesession></root>"#;
        assert!(matches!(
            read_reply(xml, false),
            Err(LaunchError::Refused(_))
        ));
    }

    #[test]
    fn an_unpaired_host_is_not_a_refusal() {
        // Worth its own case: "pair again" is a different thing to offer
        // than "try again", and 401 is the only way the host says it.
        let xml = r#"<root status_code="401" status_message="not authorized"/>"#;
        assert!(matches!(
            read_reply(xml, false),
            Err(LaunchError::NotPaired)
        ));
    }

    #[test]
    fn a_host_too_old_to_send_a_session_url_still_launched() {
        let xml = r#"<root status_code="200"><gamesession>1</gamesession></root>"#;
        assert_eq!(read_reply(xml, false).expect("launched"), None);
    }

    #[test]
    fn a_busy_host_is_the_one_to_resume() {
        let busy_xml = r#"<root status_code="200"><state>SUNSHINE_SERVER_BUSY</state></root>"#;
        let idle_xml = r#"<root status_code="200"><state>SUNSHINE_SERVER_FREE</state></root>"#;
        assert!(busy(&ServerInfo::from_xml(busy_xml, true, 0).unwrap()));
        assert!(!busy(&ServerInfo::from_xml(idle_xml, true, 0).unwrap()));
    }

    #[test]
    fn the_desktop_is_found_by_name_whatever_its_id() {
        use crate::applist::HostApp;
        let app = |name: &str, id: &str| HostApp {
            id: id.into(),
            name: name.into(),
            hdr: false,
        };
        let apps = vec![
            app("Steam Big Picture", "1ota"),
            app("Desktop", "881448767"),
        ];
        assert_eq!(desktop_app(&apps).unwrap().id, "881448767");

        // Renamed, which people do.
        let renamed = vec![app("Steam", "1"), app("Remote Desktop", "2")];
        assert_eq!(desktop_app(&renamed).unwrap().id, "2");

        // Nothing called desktop: the one entry there is beats refusing to
        // stream at all.
        let odd = vec![app("Games", "9")];
        assert_eq!(desktop_app(&odd).unwrap().id, "9");

        assert!(desktop_app(&[]).is_none());
    }

    #[test]
    fn a_cancel_names_the_client_and_nothing_else() {
        assert_eq!(query::cancel("ABC"), "/cancel?uniqueid=ABC");
    }

    #[test]
    fn a_cancel_that_closed_the_session_is_the_only_one_that_passes() {
        let closed = r#"<root status_code="200"><cancel>1</cancel></root>"#;
        assert!(read_cancel(closed).is_ok());
    }

    #[test]
    fn a_cancel_the_host_refused_is_an_error_rather_than_a_shrug() {
        // The shape that cost a monitor: HTTP 200, application status 200,
        // and the session still open. Read only the status and this is a
        // success.
        let refused = r#"<root status_code="200"><cancel>0</cancel></root>"#;
        let err = read_cancel(refused).expect_err("a refusal");
        assert!(matches!(err, LaunchError::Refused(_)));
        assert!(err.to_string().contains("close the session"));
    }

    #[test]
    fn a_cancel_refused_with_a_reason_keeps_the_hosts_words() {
        let xml = r#"<root status_code="503" status_message="Nothing is streaming"/>"#;
        let err = read_cancel(xml).expect_err("a refusal");
        assert!(err.to_string().contains("Nothing is streaming"));
    }

    #[test]
    fn a_cancel_from_a_host_that_has_forgotten_this_device_needs_pairing() {
        let xml = r#"<root status_code="401" status_message="not authorized"/>"#;
        assert!(matches!(read_cancel(xml), Err(LaunchError::NotPaired)));
    }

    #[test]
    fn a_host_that_sends_no_cancel_field_is_taken_at_its_word() {
        // What moonlight-qt does, and what a GFE-era host needs: only an
        // explicit zero is a refusal. A body with no fields at all is a
        // different thing and is still an error — see below.
        let xml = r#"<root status_code="200"><gamesession>0</gamesession></root>"#;
        assert!(read_cancel(xml).is_ok());
    }

    #[test]
    fn a_cancel_answered_with_an_empty_body_is_an_error() {
        // `ServerInfo::from_xml` refuses a 200 with no fields in it, which
        // is right: a host that answered nothing has told us nothing, and
        // reading that as "the session is closed" is the mistake this whole
        // function exists to stop.
        assert!(read_cancel(r#"<root status_code="200"/>"#).is_err());
    }

    #[test]
    fn a_cancel_answered_with_rubbish_is_an_error() {
        assert!(read_cancel("not xml at all <<<").is_err());
    }

    /// A host that takes the connection and then says nothing at all.
    ///
    /// Which is exactly the shape of the bug this is about: Sunshine's HTTPS
    /// thread blocked inside `probe_encoders()` on a Mac whose display is
    /// still waking. The accepted sockets are held rather than dropped —
    /// dropping them would be a reset, which is a different failure.
    async fn silent_host() -> std::net::SocketAddr {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("a port");
        let address = listener.local_addr().expect("an address");
        tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((stream, _)) = listener.accept().await {
                held.push(stream);
            }
        });
        address
    }

    #[tokio::test]
    async fn a_host_that_never_answers_is_a_timeout_rather_than_unreachable() {
        let address = silent_host().await;
        // A short deadline, injected here: the real one is 30 seconds, and
        // what is being checked is how the giving-up is classified rather
        // than how long it takes.
        let err = reqwest::Client::new()
            .get(format!("http://{address}/launch"))
            .timeout(Duration::from_millis(250))
            .send()
            .await
            .expect_err("a silent host answers nothing");
        assert!(
            matches!(launch_failure(&err), LaunchError::TimedOut(_)),
            "a host that took the request and went quiet is the waking case"
        );
    }

    #[tokio::test]
    async fn a_host_restarted_while_it_was_answering_is_waited_for_too() {
        use tokio::io::AsyncReadExt;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("a port");
        let address = listener.local_addr().expect("an address");
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                // Take the request, then go away without a word.
                let _ = stream.read(&mut [0u8; 1024]).await;
            }
        });
        let err = reqwest::Client::new()
            .get(format!("http://{address}/launch"))
            .timeout(Duration::from_secs(5))
            .send()
            .await
            .expect_err("cut off");
        assert!(
            matches!(launch_failure(&err), LaunchError::TimedOut(_)),
            "{err:?}"
        );
    }

    #[tokio::test]
    async fn a_host_that_refuses_the_connection_is_unreachable() {
        // Bound and dropped, so the port is certainly nobody's — which is
        // what a host looks like while its service restarts.
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("a port");
        let address = listener.local_addr().expect("an address");
        drop(listener);

        let err = reqwest::Client::new()
            .get(format!("http://{address}/launch"))
            .timeout(Duration::from_secs(5))
            .send()
            .await
            .expect_err("nothing is listening");
        assert!(
            matches!(launch_failure(&err), LaunchError::Unreachable(_)),
            "a refused connection must not read as a host that is still thinking"
        );
    }

    #[test]
    fn a_timeout_says_what_happened_without_a_timeout_in_the_words() {
        // The detail is for a log. What a person sees is a sentence, and the
        // client replaces even that when it knows the host is a Mac.
        let words = LaunchError::TimedOut("operation timed out".into()).to_string();
        assert!(words.contains("never answered"));
        assert!(words.ends_with('.'));
    }

    #[test]
    fn a_session_key_is_sixteen_bytes_of_hex_and_never_the_same_twice() {
        let a = mint_ri_key().expect("minted");
        let b = mint_ri_key().expect("minted");
        assert_eq!(a.len(), 32);
        assert!(a.chars().all(|c| c.is_ascii_hexdigit()));
        assert_ne!(a, b);
    }
}
