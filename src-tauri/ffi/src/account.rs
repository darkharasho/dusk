//! Signing in, for a client that is not the desktop app.
//!
//! The scheme is [`dusk_core::account`]'s, unchanged: this device signs its
//! pairing requests with its own key, and a host on the same account checks
//! that signature against the account's machine list and pairs with no PIN
//! and nothing on screen. A desktop host needs no update to accept one of
//! these — what goes over the wire is byte-for-byte what a desktop sends.
//!
//! # Where the secrets live
//!
//! Not here. The caller owns the keystore: every call takes the stored
//! sign-in as a JSON string and hands back a new one whenever it changed, so
//! the token and both private keys live in the iOS Keychain and nowhere
//! else. Nothing in this module writes a secret to a log, an error message
//! or a reply — a reply carries `stored`, which is the blob the caller
//! already has, and never the token on its own. It must not be given to
//! anything above the native layer.
//!
//! # Why the session is built per call
//!
//! [`AccountSession`] caches the sign-in and the machine list for the life
//! of a window, which is right for a window. A bridge has no life of its
//! own: each call arrives, blocks and returns. So each call builds a session
//! over the blob it was handed, and the caller decides how often to ask —
//! which is why [`dusk_account_machines`] says out loud that it reads GitHub
//! every time.

use std::ffi::c_char;
use std::sync::{Arc, Mutex};

use serde::Serialize;

use dusk_core::account::session::{self, AccountSession, Stored};
use dusk_core::account::{github, keys};
use dusk_core::cert_pairing::accept_reply;
use dusk_core::peer::{self, CertOutcome, Message, Outcome};

use crate::{borrow, reply_out, runtime, Reply};

/// This device can only ever connect: iOS will not let an app capture
/// another app's screen. Its entry on the account says so, so that no
/// desktop's grid offers a card for a machine nothing can be streamed from.
const CLIENT_ONLY: bool = true;

/// A session over one stored blob, and somewhere to catch a changed one.
///
/// A blob that will not parse is reported as a keystore that *failed*, not
/// as a device with no sign-in. That distinction is the whole reason
/// `AccountSession::stored` keeps it: minting over a sign-in that was merely
/// unreadable orphans this device's entry on the account and loses every
/// sealed box addressed to it.
fn session(stored: Option<&str>) -> (AccountSession, Arc<Mutex<Option<Option<String>>>>) {
    let blob = stored.map(str::to_string);
    let written: Arc<Mutex<Option<Option<String>>>> = Arc::default();
    let sink = written.clone();
    let reader = move || match &blob {
        None => Ok(None),
        Some(raw) => serde_json::from_str::<Stored>(raw)
            .map(Some)
            .map_err(|_| "the stored sign-in could not be read".to_string()),
    };
    let writer = move |s: Option<&Stored>| {
        let next = match s {
            Some(s) => Some(serde_json::to_string(s).map_err(|e| e.to_string())?),
            None => None,
        };
        *sink.lock().unwrap() = Some(next);
        Ok(())
    };
    (
        AccountSession::new(Arc::new(reader), Arc::new(writer)),
        written,
    )
}

/// The blob the caller should now keep, if this call changed it.
///
/// `Some(None)` is a sign-out: the entry is to be deleted, not left behind.
fn kept(written: &Arc<Mutex<Option<Option<String>>>>) -> Option<Option<String>> {
    written.lock().unwrap().clone()
}

fn http() -> Result<dusk_core::reqwest::Client, String> {
    dusk_core::tls::plain_client().map_err(|err| err.to_string())
}

// ------------------------------------------------------------- the replies

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AvailableOut {
    /// False when this build has no GitHub client ID, so signing in cannot
    /// work at all and the screen should say so rather than fail obscurely.
    available: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CodeOut {
    /// Kept by the caller and handed back to each poll. Not the code shown.
    device_code: String,
    /// The code the person types at `verification_url`.
    user_code: String,
    verification_url: String,
    expires_in: u64,
    /// Seconds GitHub asks to be left between polls.
    interval: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PollOut {
    /// `pending`, `slowDown` or `token`.
    status: &'static str,
    /// Present only with `token`. A secret: it goes straight to
    /// `dusk_account_finish` and the Keychain, and nowhere else.
    #[serde(skip_serializing_if = "Option::is_none")]
    token: Option<github::Tokens>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SignedInOut {
    /// The blob to keep in the Keychain, replacing whatever was there.
    stored: String,
    user: github::User,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MachinesOut {
    user: Option<github::User>,
    /// Every machine on the account, this device included.
    machines: Vec<MachineOut>,
    /// Set when GitHub has stopped accepting this sign-in, worded for a
    /// person. The screen shows it rather than letting the only symptom be
    /// every machine quietly ceasing to be yours.
    #[serde(skip_serializing_if = "Option::is_none")]
    expired: Option<String>,
    /// This device's own id on the account, so a caller can tell its entry
    /// from the rest. Not a secret: the public half of the key it names is
    /// on the list already.
    #[serde(skip_serializing_if = "Option::is_none")]
    machine: Option<String>,
    /// A new blob to keep, if reading the list changed it — a sign-in from
    /// before sealing mints a key to receive with on its first load.
    #[serde(skip_serializing_if = "Option::is_none")]
    stored: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MachineOut {
    id: String,
    name: String,
    /// Where it said it answers, read out of the sealed entry only this
    /// account's machines can open. Empty for a machine that published none.
    addresses: Vec<String>,
    /// It can only ever connect — another phone or tablet. Never something
    /// to offer a stream from.
    client: bool,
    this_machine: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PairedOut {
    /// The host's certificate, to pin and to present as paired.
    server_cert_pem: String,
    /// The id the host filed the pairing under, which is Sunshine's own.
    unique_id: String,
    /// False while the host has to wait for a stream to end before it can
    /// stream to this device. The pairing is already recorded there; a
    /// probe will report it paired once it has restarted.
    ready: bool,
}

/// What a pairing by carried PIN leaves behind. The PIN itself is not in it
/// and never leaves the call that made it up.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PairedPinOut {
    server_cert_pem: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IdentityOut {
    /// The machine's id on its account, or absent when it is signed out —
    /// which reads as "not one of yours" rather than as an error.
    #[serde(skip_serializing_if = "Option::is_none")]
    machine: Option<String>,
    name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    version: Option<String>,
}

/// What a caller branches on when a pairing fell back to the PIN.
///
/// Not an ordinary failure: nothing went wrong, this host is simply not one
/// this device can pair with silently. The words say which it was.
const USE_PIN: &str = "usePin";

// --------------------------------------------------------------- the calls

/// Whether this build can sign in at all.
#[no_mangle]
pub extern "C" fn dusk_account_available() -> *mut c_char {
    reply_out(Reply::ok(AvailableOut {
        available: github::client_id().is_some(),
    }))
}

/// Start signing in: ask GitHub for a code for the person to type.
#[no_mangle]
pub extern "C" fn dusk_account_begin() -> *mut c_char {
    let Some(client_id) = github::client_id() else {
        return reply_out(Reply::<CodeOut>::err(
            "This build of Dusk was made without GitHub sign-in.",
        ));
    };
    runtime().block_on(async move {
        let http = match http() {
            Ok(http) => http,
            Err(err) => return reply_out(Reply::<CodeOut>::err(err)),
        };
        match github::start(&http, &client_id).await {
            Ok(code) => reply_out(Reply::ok(CodeOut {
                device_code: code.device_code,
                user_code: code.user_code,
                verification_url: github::VERIFICATION_URL.to_string(),
                expires_in: code.expires_in,
                interval: code.interval.max(5),
            })),
            Err(err) => reply_out(Reply::<CodeOut>::err(err)),
        }
    })
}

/// Ask once whether the code has been entered yet.
///
/// One poll, not a loop: the waiting belongs to the caller, which has a
/// screen to keep alive and a Cancel button on it. Respect the `interval`
/// the device code came with, and back off by five seconds each time this
/// answers `slowDown` — that is GitHub's rule, not a suggestion.
///
/// # Safety
/// `device_code` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_account_poll(device_code: *const c_char) -> *mut c_char {
    let Some(device_code) = borrow(device_code) else {
        return std::ptr::null_mut();
    };
    let Some(client_id) = github::client_id() else {
        return reply_out(Reply::<PollOut>::err(
            "This build of Dusk was made without GitHub sign-in.",
        ));
    };
    let device_code = device_code.to_string();
    runtime().block_on(async move {
        let http = match http() {
            Ok(http) => http,
            Err(err) => return reply_out(Reply::<PollOut>::err(err)),
        };
        let answer = match github::poll(&http, &client_id, &device_code).await {
            github::Poll::Pending => PollOut {
                status: "pending",
                token: None,
            },
            github::Poll::SlowDown => PollOut {
                status: "slowDown",
                token: None,
            },
            github::Poll::Token(tokens) => PollOut {
                status: "token",
                token: Some(tokens),
            },
            github::Poll::Failed(err) => return reply_out(Reply::<PollOut>::err(err)),
        };
        reply_out(Reply::ok(answer))
    })
}

/// Finish signing in: record it and publish this device to the account.
///
/// `stored` is whatever the keystore already holds, or null. It matters:
/// signing in again as the same person keeps this device's machine id, so
/// its entry on the account is replaced rather than joined by a stale one.
/// A `stored` that cannot be read stops the sign-in rather than minting a
/// new identity over one that may simply have been unreadable.
///
/// # Safety
/// Every pointer must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_account_finish(
    stored: *const c_char,
    token: *const c_char,
    device_name: *const c_char,
) -> *mut c_char {
    let (Some(token), Some(device_name)) = (borrow(token), borrow(device_name)) else {
        return std::ptr::null_mut();
    };
    let held = borrow(stored).map(str::to_string);
    let (token, device_name) = (token.to_string(), device_name.to_string());
    runtime().block_on(async move {
        let Ok(tokens) = serde_json::from_str::<github::Tokens>(&token) else {
            return reply_out(Reply::<SignedInOut>::err(
                "Dusk could not read what GitHub handed back. Sign in again.",
            ));
        };
        let http = match http() {
            Ok(http) => http,
            Err(err) => return reply_out(Reply::<SignedInOut>::err(err)),
        };
        let (session, written) = session(held.as_deref());
        match session::finish(&http, &session, tokens, &device_name, CLIENT_ONLY).await {
            Ok(user) => match kept(&written).flatten() {
                Some(stored) => reply_out(Reply::ok(SignedInOut { stored, user })),
                // Unreachable: `finish` writes before it returns. Said
                // plainly rather than papered over, because a sign-in that
                // was not kept is a device that is a stranger again next
                // launch.
                None => reply_out(Reply::<SignedInOut>::err(
                    "Dusk signed in but could not keep the sign-in.",
                )),
            },
            // The last step only reads the list back. By then this device is
            // on it and the sign-in is written, so failing here would drop
            // the one copy of the key just published: the next try would
            // mint another and leave this entry orphaned beside it.
            Err(err) => match kept_sign_in(&session, &written).await {
                Some(signed_in) => reply_out(Reply::ok(signed_in)),
                None => reply_out(Reply::<SignedInOut>::err(err)),
            },
        }
    })
}

/// The sign-in a call wrote, if it wrote one before it failed.
async fn kept_sign_in(
    session: &AccountSession,
    written: &Arc<Mutex<Option<Option<String>>>>,
) -> Option<SignedInOut> {
    let stored = kept(written).flatten()?;
    let user = session.view().await.user?;
    Some(SignedInOut { stored, user })
}

/// Read the account's machine list.
///
/// **Goes to GitHub every time.** There is no cache between calls — the
/// bridge has no life of its own — so this is for a launch, a sign-in, and a
/// timer measured in minutes. Calling it on a grid's poll tick would spend
/// the account's whole rate limit on it.
///
/// # Safety
/// `stored` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_account_machines(stored: *const c_char) -> *mut c_char {
    let held = borrow(stored).map(str::to_string);
    runtime().block_on(async move {
        let http = match http() {
            Ok(http) => http,
            Err(err) => return reply_out(Reply::<MachinesOut>::err(err)),
        };
        let (session, written) = session(held.as_deref());
        let view = session.view().await;
        if let Some(unreadable) = view.unreadable {
            return reply_out(Reply::<MachinesOut>::err(unreadable));
        }
        if view.user.is_none() {
            // Signed out is not a failure. An empty list with nobody signed
            // in is the honest answer, and the screen shows the prompt.
            return reply_out(Reply::ok(MachinesOut {
                user: None,
                machines: Vec::new(),
                expired: None,
                machine: None,
                stored: kept(&written).flatten(),
            }));
        }
        if let Err(err) = session.read_list(&http).await {
            // Said rather than answered with an empty list: an empty list is
            // indistinguishable from "none of these are yours", which is the
            // confusion this whole module exists to avoid.
            return reply_out(Reply::<MachinesOut>::err(err));
        }
        let own = session.machine_id().await;
        let mut machines: Vec<MachineOut> = session
            .machines_on_account()
            .await
            .into_iter()
            .map(|m| MachineOut {
                this_machine: Some(&m.id) == own.as_ref(),
                id: m.id,
                name: m.name,
                addresses: m.addresses,
                client: m.client,
            })
            .collect();
        // This device first, then by name, as the desktop's Account screen
        // orders the same list.
        machines.sort_by(|a, b| {
            b.this_machine
                .cmp(&a.this_machine)
                .then(a.name.cmp(&b.name))
        });
        reply_out(Reply::ok(MachinesOut {
            user: view.user,
            machines,
            expired: session.expiry_notice().await,
            machine: own,
            stored: kept(&written).flatten(),
        }))
    })
}

/// Sign out: forget the sign-in and take this device off the account's list,
/// so the other machines stop trusting it.
///
/// Best effort against GitHub — a device signing out with no network should
/// still sign out — so this answers `true` either way, and the caller clears
/// the keystore regardless. An entry GitHub would not let go of stays until
/// it is removed by hand.
///
/// # Safety
/// `stored` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_account_sign_out(stored: *const c_char) -> *mut c_char {
    let held = borrow(stored).map(str::to_string);
    runtime().block_on(async move {
        let http = match http() {
            Ok(http) => http,
            Err(err) => return reply_out(Reply::<bool>::err(err)),
        };
        let (session, _written) = session(held.as_deref());
        session::sign_out(&http, &session).await;
        reply_out(Reply::ok(true))
    })
}

/// Pair with a host by certificate, with no PIN and nothing on its screen.
///
/// This device sends its certificate signed for that host; the host checks
/// the signature against the account's machine list and replies with its own
/// certificate, signed back. Both halves are checked here, so a reply that
/// names another host, or that is not signed by one of your machines, is
/// refused.
///
/// `{"ok":false,"kind":"usePin"}` means nothing went wrong and the PIN is
/// the way in: a host that is not one of yours, one too old to know the
/// request, or one that declined. Fall back, do not retry.
///
/// `host_unique_id` is Sunshine's id for the host, which a probe already
/// supplies. It is signed into the request, so a pairing meant for one host
/// cannot be replayed at another.
///
/// # Safety
/// Every pointer must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_account_pair_cert(
    stored: *const c_char,
    address: *const c_char,
    host_unique_id: *const c_char,
    cert_pem: *const c_char,
    device_name: *const c_char,
) -> *mut c_char {
    let (Some(address), Some(host_unique_id), Some(cert), Some(device_name)) = (
        borrow(address),
        borrow(host_unique_id),
        borrow(cert_pem),
        borrow(device_name),
    ) else {
        return std::ptr::null_mut();
    };
    let held = borrow(stored).map(str::to_string);
    let (address, host_unique_id) = (address.to_string(), host_unique_id.to_string());
    let (cert, device_name) = (cert.to_string(), device_name.to_string());

    runtime().block_on(async move {
        let http = match http() {
            Ok(http) => http,
            Err(err) => return reply_out(Reply::<PairedOut>::err(err)),
        };
        let (session, _written) = session(held.as_deref());
        // The host's reply is signed by *its* machine key, so its entry has
        // to be in hand before the reply can be checked. Read first, not
        // after: a list read in the middle of the exchange would be a second
        // GitHub round trip while the host waits.
        if let Err(err) = session.read_list(&http).await {
            eprintln!("dusk: could not read the account's machine list ({err}); using the PIN");
        }
        let Some(proof) = session
            .sign(&keys::cert_request_message(&cert, &host_unique_id))
            .await
        else {
            return reply_out(Reply::<PairedOut>::failed(
                "This device is not signed in, so it cannot pair without a PIN.",
                Some(USE_PIN),
            ));
        };

        let host = peer::host_part(&address).to_string();
        let request = Message::PairCert {
            name: device_name,
            cert: cert.clone(),
            proof,
        };
        let reply = peer::ask_cert(&host, request).await;
        let declined = match &reply {
            CertOutcome::Declined(reason) => Some(reason.clone()),
            _ => None,
        };
        let vouches = |proof, message: Vec<u8>| {
            let session = &session;
            let http = &http;
            async move { session.vouches_for(http, &proof, &message).await }
        };
        match accept_reply(&cert, &host_unique_id, reply, vouches).await {
            Some((server_cert, unique_id, ready)) => reply_out(Reply::ok(PairedOut {
                server_cert_pem: server_cert,
                unique_id,
                ready,
            })),
            None => reply_out(Reply::<PairedOut>::failed(
                declined
                    .unwrap_or_else(|| "That machine would not pair without a PIN.".to_string()),
                Some(USE_PIN),
            )),
        }
    })
}

/// A PIN this device made up, for a pairing nobody is going to be shown.
///
/// Four digits because that is what the handshake hashes; random because the
/// host's Dusk is about to be handed it over the network, and a predictable
/// one would let anyone who could reach the host finish a pairing someone
/// else started. It is never returned, never logged and never on screen.
fn carried_pin() -> Result<String, String> {
    let mut bytes = [0u8; 2];
    getrandom::getrandom(&mut bytes)
        .map_err(|e| format!("the system would not supply randomness: {e}"))?;
    Ok(format!("{:04}", u16::from_be_bytes(bytes) % 10_000))
}

/// Pair with one of your own machines by handing its Dusk the PIN.
///
/// The fallback for a host that is on your account and will not pair by
/// certificate — one that cannot read its own certificate, say. The desktop
/// has done this from the start (`commands::pair_device`): make up a PIN,
/// begin the ordinary pairing with it, and ask the host's Dusk to enter that
/// PIN itself, signed, so nobody is shown anything.
///
/// **Only for a machine on your own account.** It is the signature that
/// makes the host enter the PIN without asking a person, and a machine that
/// is not yours will not take it — but a caller must not try it anyway: a
/// stranger's Dusk would put a prompt in front of whoever is sitting there.
///
/// The ordering is the desktop's and it matters. The client's half starts
/// first, because Sunshine refuses a PIN nobody is waiting on; the host is
/// asked second. Both run together and the first useful answer wins.
///
/// A host whose Dusk does not answer is not waited out: unlike the desktop,
/// nobody here is being shown a PIN to type, so there is nothing to wait for
/// and the call returns rather than holding a pairing open for two minutes.
///
/// `device_name` is what the host files the pairing under, on both halves:
/// Sunshine's own paired-client list and the Dusk beside it. It has to be
/// given rather than taken from the system, because every iPhone calls
/// itself `localhost` — and a real host duly filed the phone as that.
///
/// # Safety
/// Every pointer must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn dusk_account_pair_pin(
    stored: *const c_char,
    address: *const c_char,
    http_port: u16,
    https_port: u16,
    cert_pem: *const c_char,
    key_pem: *const c_char,
    unique_id: *const c_char,
    device_name: *const c_char,
) -> *mut c_char {
    let (Some(address), Some(cert), Some(key), Some(unique_id), Some(device_name)) = (
        borrow(address),
        borrow(cert_pem),
        borrow(key_pem),
        borrow(unique_id),
        borrow(device_name),
    ) else {
        return std::ptr::null_mut();
    };
    let held = borrow(stored).map(str::to_string);
    let (address, cert, key) = (address.to_string(), cert.to_string(), key.to_string());
    let (unique_id, device_name) = (unique_id.to_string(), device_name.to_string());

    runtime().block_on(async move {
        use dusk_core::pairing::{self, crypto::HashAlgo, ClientInfo, HostAddress, PairError};

        let pin = match carried_pin() {
            Ok(pin) => pin,
            Err(err) => return reply_out(Reply::<PairedPinOut>::err(err)),
        };
        // Signed first, before anything is sent or even built: with no
        // signature the host's Dusk would ask whoever is sitting at it to
        // allow a pairing nobody there began, which is worse than falling
        // back to a PIN on screen.
        let (session, _written) = session(held.as_deref());
        let Some(proof) = session.proof(&pin).await else {
            return reply_out(Reply::<PairedPinOut>::err(
                "This device is not signed in, so it cannot hand a machine its PIN.",
            ));
        };

        let Some(identity) =
            dusk_core::ClientIdentity::from_parts(cert.into_bytes(), key.into_bytes())
        else {
            return reply_out(Reply::<PairedPinOut>::err(
                "that certificate and key are not a usable identity",
            ));
        };
        let http = match http() {
            Ok(http) => http,
            Err(err) => return reply_out(Reply::<PairedPinOut>::err(err)),
        };

        // Which hash this host wants, rather than assuming: an older one
        // would fail at the first comparison with nothing useful to say.
        let algo = match dusk_core::serverinfo::query_http(&http, &address, http_port).await {
            Ok(info) => {
                HashAlgo::for_app_version(info.fields.get("appversion").map(String::as_str))
            }
            Err(err) => return reply_out(Reply::<PairedPinOut>::err(err.to_string())),
        };

        let pairing = pairing::pair(
            &http,
            HostAddress {
                address: &address,
                http_port,
                https_port,
            },
            &identity,
            ClientInfo {
                unique_id: &unique_id,
                device_name: &device_name,
            },
            &pin,
            algo,
        );
        tokio::pin!(pairing);
        // This device's own name, not `host_name()`: every iPhone calls
        // itself `localhost`, and a real host filed the phone under that.
        let asking = peer::ask(
            peer::host_part(&address),
            &pin,
            &device_name,
            Some(proof),
            || {},
        );
        tokio::pin!(asking);

        let mut asked = false;
        loop {
            tokio::select! {
                done = &mut pairing => {
                    return match done {
                        Ok(paired) => reply_out(Reply::ok(PairedPinOut {
                            server_cert_pem: paired.server_cert_pem,
                        })),
                        // Not a wrong PIN anyone typed: this device made it
                        // up and handed it over. A host that says so has
                        // taken a different one, from somewhere else.
                        Err(PairError::WrongPin) => reply_out(Reply::<PairedPinOut>::err(
                            "That machine was in the middle of another pairing.",
                        )),
                        Err(err) => reply_out(Reply::<PairedPinOut>::err(err.to_string())),
                    };
                }
                outcome = &mut asking, if !asked => {
                    asked = true;
                    match outcome {
                        // Nobody there to enter it, and nobody here to be
                        // shown it. Returning drops the pairing rather than
                        // leaving the host waiting on a PIN that is never
                        // coming.
                        Outcome::NoPeer => return reply_out(Reply::<PairedPinOut>::err(
                            "That machine is not running Dusk, so it needs a PIN typed on it.",
                        )),
                        // It is in Sunshine; the handshake finishes itself.
                        Outcome::Accepted => {}
                        Outcome::Declined(reason) =>
                            return reply_out(Reply::<PairedPinOut>::err(reason)),
                    }
                }
            }
        }
    })
}

/// Which machine is this?
///
/// Asked so a grid can be the machines on your account rather than whatever
/// is advertising on the network: the account's list is keyed by machine id,
/// and a name will not join the two — a Mac can be one thing on the account
/// and another over Bonjour. Nothing secret comes back; the public half of
/// the id is already on the account's list.
///
/// An error means nothing answered, or a Dusk too old to know the question
/// did. That is not a fault: a machine Dusk cannot identify is one the grid
/// cannot claim as yours, which is the honest answer rather than a guess.
///
/// # Safety
/// `address` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_identify(address: *const c_char) -> *mut c_char {
    let Some(address) = borrow(address) else {
        return std::ptr::null_mut();
    };
    let address = peer::host_part(address).to_string();
    runtime().block_on(async move {
        match peer::identify(&address).await {
            Some(found) => reply_out(Reply::ok(IdentityOut {
                machine: found.machine,
                name: found.name,
                version: found.dusk.map(|d| d.version),
            })),
            None => reply_out(Reply::<IdentityOut>::err(
                "that machine did not say which one it is; \
                 it may not be running Dusk, or may be too old to answer",
            )),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;
    use std::ffi::{CStr, CString};

    fn taken(ptr: *mut c_char) -> Value {
        assert!(!ptr.is_null(), "the call rejected its own arguments");
        let json = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
        unsafe { crate::dusk_string_free(ptr) };
        serde_json::from_str(&json).expect("a reply is JSON")
    }

    #[test]
    fn a_sign_in_that_was_written_survives_a_failure_after_it() {
        // Publishing worked and reading the list back did not. Dropping the
        // sign-in there would orphan the entry just published.
        let blob = a_stored_sign_in();
        let (signed_in, written) = session(Some(&blob));
        runtime().block_on(async {
            assert!(kept_sign_in(&signed_in, &written).await.is_none());
            *written.lock().unwrap() = Some(Some(blob.clone()));
            let kept = kept_sign_in(&signed_in, &written).await.expect("kept");
            assert_eq!(kept.stored, blob);
        });
    }

    /// A stored blob for a signed-in device, in the shape the keystore
    /// round-trips. Written out by hand rather than by `finish`, which would
    /// need GitHub on the other end.
    fn a_stored_sign_in() -> String {
        serde_json::to_string(&serde_json::json!({
            "token": "gho_x",
            "user": {"id": 42, "login": "darkharasho", "avatarUrl": ""},
            "machine": "aa11bb22",
            "key": hex_of_a_key(),
            "list": null,
        }))
        .unwrap()
    }

    /// A real Ed25519 key in the form the keystore holds, so the blob parses
    /// as a usable sign-in rather than merely as JSON.
    fn hex_of_a_key() -> String {
        dusk_core::account::keys::MachineKey::generate()
            .unwrap()
            .pkcs8_hex()
    }

    #[test]
    fn a_null_argument_is_refused_rather_than_guessed_at() {
        assert!(unsafe { dusk_account_poll(std::ptr::null()) }.is_null());
        assert!(unsafe { dusk_identify(std::ptr::null()) }.is_null());
        let s = CString::new("x").unwrap();
        assert!(unsafe {
            dusk_account_pair_cert(
                std::ptr::null(),
                std::ptr::null(),
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
            )
        }
        .is_null());
    }

    #[test]
    fn a_build_says_whether_it_can_sign_in_at_all() {
        // Not an error either way: a build made without the client ID has to
        // say sign-in is unavailable, not fail somewhere obscure.
        let v = taken(dusk_account_available());
        assert_eq!(v["ok"], true);
        assert!(v["value"]["available"].is_boolean());
    }

    #[test]
    fn a_device_with_no_sign_in_has_an_empty_list_and_no_error() {
        // Signed out is a settled answer, not a failure: the screen shows
        // the prompt to sign in rather than a red notice.
        let v = taken(unsafe { dusk_account_machines(std::ptr::null()) });
        assert_eq!(v["ok"], true, "{v}");
        assert!(v["value"]["user"].is_null());
        assert_eq!(v["value"]["machines"].as_array().unwrap().len(), 0);
    }

    #[test]
    fn a_stored_sign_in_that_will_not_parse_is_a_failure_not_a_fresh_device() {
        // The rule that cost two machines their entries on the account:
        // "could not read the keystore" must never be treated as "nothing
        // stored", or the next sign-in mints a replacement identity and
        // orphans the one this device has.
        let junk = CString::new("{not json").unwrap();
        let v = taken(unsafe { dusk_account_machines(junk.as_ptr()) });
        assert_eq!(v["ok"], false, "{v}");
        assert!(v["error"].as_str().unwrap().contains("keystore"), "{v}");
    }

    #[tokio::test]
    async fn a_stored_blob_round_trips_through_the_session_it_is_read_by() {
        let blob = a_stored_sign_in();
        let (session, _written) = session(Some(&blob));
        assert_eq!(session.machine_id().await.as_deref(), Some("aa11bb22"));
        let view = session.view().await;
        assert_eq!(view.user.as_ref().map(|u| u.id), Some(42));
        assert!(view.unreadable.is_none());
    }

    #[tokio::test]
    async fn signing_a_request_needs_a_sign_in_and_nothing_else() {
        // The proof a host checks. Produced from the blob alone — no
        // network, no window — which is what makes a phone able to send one.
        let blob = a_stored_sign_in();
        let (signed_in, _) = session(Some(&blob));
        let message = keys::cert_request_message("-----BEGIN CERTIFICATE-----\nX\n", "HOST-ID");
        let proof = signed_in.sign(&message).await.expect("signed in");
        assert_eq!(proof.account, 42);
        assert_eq!(proof.machine, "aa11bb22");

        let (signed_out, _) = session(None);
        assert!(
            signed_out.sign(&message).await.is_none(),
            "signed out signs nothing"
        );
    }

    #[test]
    fn a_host_with_no_dusk_falls_back_to_the_pin_rather_than_failing() {
        // Nothing answers on Dusk's port here, which is the ordinary case
        // for a host that is up and not running Dusk. The caller has to be
        // able to tell that from a real failure, because one means "show a
        // PIN" and the other means "say something went wrong".
        let addr = CString::new("127.0.0.2").unwrap();
        let id = CString::new("HOST-ID").unwrap();
        let cert = CString::new("-----BEGIN CERTIFICATE-----\nX\n").unwrap();
        let name = CString::new("Pocket").unwrap();
        let v = taken(unsafe {
            dusk_account_pair_cert(
                std::ptr::null(),
                addr.as_ptr(),
                id.as_ptr(),
                cert.as_ptr(),
                name.as_ptr(),
            )
        });
        assert_eq!(v["ok"], false);
        assert_eq!(v["kind"], "usePin", "{v}");
    }

    #[test]
    fn a_carried_pin_is_four_digits_and_not_always_the_same() {
        // Four because that is what the handshake hashes; random because the
        // host's Dusk is handed it over the network.
        let mut seen = std::collections::HashSet::new();
        for _ in 0..50 {
            let pin = carried_pin().expect("the system has randomness");
            assert_eq!(pin.len(), 4, "{pin}");
            assert!(pin.chars().all(|c| c.is_ascii_digit()), "{pin}");
            seen.insert(pin);
        }
        assert!(seen.len() > 1, "a constant PIN would be guessable");
    }

    #[test]
    fn handing_a_pin_to_a_machine_needs_a_sign_in_first() {
        // Signed out there is no proof to send, so the host's Dusk would put
        // a prompt in front of whoever is sitting at it — for a pairing
        // nobody there started. Refused before anything is sent.
        let addr = CString::new("127.0.0.2").unwrap();
        let s = CString::new("x").unwrap();
        let v = taken(unsafe {
            dusk_account_pair_pin(
                std::ptr::null(),
                addr.as_ptr(),
                47989,
                47984,
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
            )
        });
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().unwrap().contains("signed in"), "{v}");
    }

    #[test]
    fn handing_a_pin_refuses_arguments_it_cannot_use() {
        let s = CString::new("x").unwrap();
        assert!(unsafe {
            dusk_account_pair_pin(
                std::ptr::null(),
                std::ptr::null(),
                47989,
                47984,
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
            )
        }
        .is_null());
    }

    #[test]
    fn no_reply_from_a_carried_pin_pairing_carries_the_pin() {
        // The one secret this call invents. It is handed to the host over
        // the network and must not come back out, into a log or a screen.
        let addr = CString::new("127.0.0.2").unwrap();
        let s = CString::new("x").unwrap();
        let v = taken(unsafe {
            dusk_account_pair_pin(
                std::ptr::null(),
                addr.as_ptr(),
                47989,
                47984,
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
            )
        });
        let text = v.to_string();
        assert!(!text.contains("pin\":\""), "{text}");
    }

    #[test]
    fn asking_a_machine_with_no_dusk_who_it_is_is_an_error_reply() {
        let addr = CString::new("127.0.0.2").unwrap();
        let v = taken(unsafe { dusk_identify(addr.as_ptr()) });
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().unwrap().contains("Dusk"));
    }

    #[test]
    fn no_reply_carries_a_token_or_a_private_key() {
        // The property the Keychain rules depend on: nothing a caller may
        // hand upwards contains a secret. `stored` is the exception and is
        // named as one — it is the blob the keystore already holds.
        let v = taken(unsafe { dusk_account_machines(std::ptr::null()) });
        let text = v.to_string();
        assert!(!text.contains("gho_"), "{text}");
        assert!(!text.contains("PRIVATE KEY"), "{text}");
    }
}
