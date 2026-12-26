//! A C ABI over `dusk-core`, for clients that are not the desktop app.
//!
//! # Why JSON rather than a modelled ABI
//!
//! Everything core returns already derives `Serialize`, so describing each
//! type a second time in C — and keeping the two descriptions in step — buys
//! nothing. One string type crosses the boundary and the caller decodes it
//! with the `Codable` conformance it was going to write anyway. The cost is
//! a parse on each call, against network round-trips measured in
//! milliseconds.
//!
//! # The contract
//!
//! Every function returning `*mut c_char` returns a NUL-terminated UTF-8
//! JSON document that the caller **must** release with [`dusk_string_free`].
//! A null return means the arguments themselves were unusable — a null or
//! non-UTF-8 pointer — and is the only failure not reported as JSON.
//! Everything else, including an unreachable host, comes back as
//! `{"ok":false,"error":"…"}`.
//!
//! Calls block. A caller gets a thread and a result, and the host language
//! decides which thread that is; on Swift that means `Task.detached` or an
//! actor, not the main one.

use std::ffi::{c_char, CStr, CString};

use serde::Serialize;

mod account;

use dusk_core::identity::ClientIdentity;
use dusk_core::model::{Activity, PairingState, ServerDetails};
use dusk_core::serverinfo;

// ------------------------------------------------------------------ runtime

/// One runtime for the process.
///
/// Built on first use and never torn down: a client probes hosts for as long
/// as it is open, and standing one up per call would pay for thread creation
/// on every probe.
pub(crate) fn runtime() -> &'static tokio::runtime::Runtime {
    use std::sync::OnceLock;
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .worker_threads(2)
            .thread_name("dusk-ffi")
            .build()
            .expect("a tokio runtime")
    })
}

// ------------------------------------------------------------------ replies

/// What every call answers with.
///
/// Tagged rather than bare so a caller decodes one shape and branches, and
/// so an error is never mistaken for a host that answered nothing.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Reply<T: Serialize> {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    value: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
    /// Which failure this is, for a caller that has to branch on it rather
    /// than show it.
    ///
    /// Absent for every failure that is not one of a known few. `error` is
    /// the words and may be reworded freely; this is the handle, and a
    /// caller matching on the words instead would break the next time they
    /// are improved.
    #[serde(skip_serializing_if = "Option::is_none")]
    kind: Option<&'static str>,
}

impl<T: Serialize> Reply<T> {
    pub(crate) fn ok(value: T) -> Self {
        Self {
            ok: true,
            value: Some(value),
            error: None,
            kind: None,
        }
    }
    pub(crate) fn err(error: impl Into<String>) -> Self {
        Self::failed(error, None)
    }
    pub(crate) fn failed(error: impl Into<String>, kind: Option<&'static str>) -> Self {
        Self {
            ok: false,
            value: None,
            error: Some(error.into()),
            kind,
        }
    }
}

/// Serialise a reply and hand ownership to the caller.
pub(crate) fn reply_out<T: Serialize>(reply: Reply<T>) -> *mut c_char {
    let json = serde_json::to_string(&reply).unwrap_or_else(|err| {
        // A reply that will not serialise is a bug here, not a caller error,
        // but returning null would read as "bad arguments". Hand back a
        // hand-built error instead so the caller still sees the shape.
        format!(
            r#"{{"ok":false,"error":"dusk-ffi could not encode its reply: {}"}}"#,
            err.to_string().replace('"', "'")
        )
    });
    match CString::new(json) {
        Ok(c) => c.into_raw(),
        // Only reachable if the JSON held an interior NUL, which serde_json
        // does not emit.
        Err(_) => std::ptr::null_mut(),
    }
}

/// Borrow a C string as `&str`, or `None` if it is null or not UTF-8.
///
/// # Safety
/// `ptr` must be null or a valid NUL-terminated string.
pub(crate) unsafe fn borrow<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    CStr::from_ptr(ptr).to_str().ok()
}

// ----------------------------------------------------------------- the calls

/// Release a string handed out by this library.
///
/// # Safety
/// `ptr` must be null, or a pointer this library returned and that has not
/// already been freed.
#[no_mangle]
pub unsafe extern "C" fn dusk_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

/// Which Dusk this is. A smoke test for the whole bridge: if this answers,
/// the library is linked, the ABI matches and strings cross intact.
#[no_mangle]
pub extern "C" fn dusk_version() -> *mut c_char {
    reply_out(Reply::ok(env!("CARGO_PKG_VERSION")))
}

/// What a minted identity is, on the way out.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IdentityOut {
    cert_pem: String,
    key_pem: String,
    /// The id a host files this client's pairing under.
    ///
    /// Minted here rather than by the caller because it has to be minted
    /// *with* the certificate: an identity without its id cannot pair, and
    /// an id without its certificate pairs as a client that cannot then
    /// connect. Sunshine keys its paired-client list on this and every
    /// later request must carry the same one.
    unique_id: String,
}

/// Mint a client identity, for a client with no moonlight-qt to borrow from.
///
/// The caller keeps both halves — the Keychain is the right place on Apple
/// platforms — and passes them back to every call that needs them. Minting
/// twice means pairing twice: see `ClientIdentity::generate`.
///
/// # Safety
/// `common_name` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_identity_generate(common_name: *const c_char) -> *mut c_char {
    let Some(name) = borrow(common_name) else {
        return std::ptr::null_mut();
    };
    let unique_id = match random_unique_id() {
        Ok(id) => id,
        Err(err) => return reply_out(Reply::<IdentityOut>::err(err)),
    };
    match ClientIdentity::generate(name) {
        Ok(id) => reply_out(Reply::ok(IdentityOut {
            // `generate` only ever produces PEM, so these cannot fail.
            cert_pem: String::from_utf8_lossy(&id.cert_pem).into_owned(),
            key_pem: String::from_utf8_lossy(&id.key_pem).into_owned(),
            unique_id,
        })),
        Err(err) => reply_out(Reply::<IdentityOut>::err(err)),
    }
}

/// Sixteen hex characters, uppercased.
///
/// Uppercase because Sunshine's own ids are, and a host's paired-client list
/// is easier to read when they match.
fn random_unique_id() -> Result<String, String> {
    let mut bytes = [0u8; 8];
    getrandom::getrandom(&mut bytes)
        .map_err(|e| format!("the system would not supply randomness: {e}"))?;
    Ok(dusk_core::hex::hex(&bytes).to_uppercase())
}

/// What a completed pairing leaves behind.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PairedOut {
    /// The host's certificate, so a client can pin it later and notice a
    /// host that has minted a new one.
    server_cert_pem: String,
}

/// Pair with a host, using a PIN the person types on that host.
///
/// **This blocks for as long as they take.** Sunshine refuses a PIN nobody
/// is waiting on, so the exchange begins and then waits — which means the
/// PIN has to be on screen *before* this is called, not after it returns.
/// Getting that backwards gives a pairing that always times out.
///
/// The hash the host wants is deliberately not an argument. This probes
/// `serverinfo` on the plain port and derives it, because a caller cannot
/// reasonably know and a wrong choice fails at the first comparison with
/// nothing useful to say.
///
/// A wrong PIN comes back as `kind: "wrongPin"` — the one failure worth
/// offering a retry for. Everything else, including a host that cannot be
/// reached, comes back with no kind at all.
///
/// # Safety
/// Every pointer must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn dusk_pair(
    address: *const c_char,
    http_port: u16,
    https_port: u16,
    cert_pem: *const c_char,
    key_pem: *const c_char,
    unique_id: *const c_char,
    device_name: *const c_char,
    pin: *const c_char,
) -> *mut c_char {
    let (Some(address), Some(cert), Some(key), Some(unique_id), Some(device_name), Some(pin)) = (
        borrow(address),
        borrow(cert_pem),
        borrow(key_pem),
        borrow(unique_id),
        borrow(device_name),
        borrow(pin),
    ) else {
        return std::ptr::null_mut();
    };
    let (address, cert, key) = (address.to_string(), cert.to_string(), key.to_string());
    let (unique_id, device_name, pin) = (
        unique_id.to_string(),
        device_name.to_string(),
        pin.to_string(),
    );

    runtime().block_on(async move {
        use dusk_core::pairing::{self, crypto::HashAlgo, ClientInfo, HostAddress, PairError};

        let Some(identity) = ClientIdentity::from_parts(cert.into_bytes(), key.into_bytes()) else {
            return reply_out(Reply::<PairedOut>::err(
                "that certificate and key are not a usable identity",
            ));
        };
        let plain = match dusk_core::tls::plain_client() {
            Ok(client) => client,
            Err(err) => return reply_out(Reply::<PairedOut>::err(err.to_string())),
        };

        // Ask which hash this host wants rather than assuming. A host too
        // old for SHA-256 would otherwise fail at the first comparison.
        let algo = match serverinfo::query_http(&plain, &address, http_port).await {
            Ok(info) => {
                HashAlgo::for_app_version(info.fields.get("appversion").map(String::as_str))
            }
            Err(err) => return reply_out(Reply::<PairedOut>::err(err.to_string())),
        };

        let paired = pairing::pair(
            &plain,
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
        )
        .await;

        match paired {
            Ok(paired) => reply_out(Reply::ok(PairedOut {
                server_cert_pem: paired.server_cert_pem,
            })),
            Err(PairError::WrongPin) => reply_out(Reply::<PairedOut>::failed(
                PairError::WrongPin.to_string(),
                Some("wrongPin"),
            )),
            Err(err) => reply_out(Reply::<PairedOut>::err(err.to_string())),
        }
    })
}

/// What a probe found.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct HostOut {
    /// Sunshine's stable per-host id. The key two addresses for one machine
    /// collapse onto, so a client should prefer it over the address.
    unique_id: Option<String>,
    hostname: Option<String>,
    rtt_ms: u32,
    pairing: PairingState,
    activity: Activity,
    details: ServerDetails,
    /// Whether the answer came from the TLS port with a certificate
    /// presented, which is the only case where `pairing` means anything.
    authenticated: bool,
}

impl From<serverinfo::ServerInfo> for HostOut {
    fn from(info: serverinfo::ServerInfo) -> Self {
        Self {
            unique_id: info.unique_id().map(str::to_string),
            hostname: info.hostname().map(str::to_string),
            rtt_ms: info.rtt_ms,
            pairing: info.pairing(),
            activity: info.activity(),
            details: info.details(),
            authenticated: info.authenticated,
        }
    }
}

/// Probe a host over the plain GameStream port: is it up, and is it busy?
///
/// Cannot tell paired from unpaired — Sunshine answers `PairStatus` as 0 to
/// everyone over plain HTTP — so `pairing` comes back `unknown`. Use
/// [`dusk_probe_host_tls`] once there is an identity to present.
///
/// # Safety
/// `address` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_probe_host(address: *const c_char, port: u16) -> *mut c_char {
    let Some(address) = borrow(address) else {
        return std::ptr::null_mut();
    };
    let address = address.to_string();
    runtime().block_on(async move {
        let client = match dusk_core::tls::plain_client() {
            Ok(client) => client,
            Err(err) => return reply_out(Reply::<HostOut>::err(err.to_string())),
        };
        match serverinfo::query_http(&client, &address, port).await {
            Ok(info) => reply_out(Reply::ok(HostOut::from(info))),
            Err(err) => reply_out(Reply::<HostOut>::err(err.to_string())),
        }
    })
}

/// Probe a host over TLS with `cert_pem`/`key_pem` presented.
///
/// The only way to learn whether this client is paired: the host answers
/// `PairStatus` against the certificate it is talking to.
///
/// # Safety
/// All three pointers must be null or valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn dusk_probe_host_tls(
    address: *const c_char,
    port: u16,
    cert_pem: *const c_char,
    key_pem: *const c_char,
) -> *mut c_char {
    let (Some(address), Some(cert), Some(key)) =
        (borrow(address), borrow(cert_pem), borrow(key_pem))
    else {
        return std::ptr::null_mut();
    };
    let (address, cert, key) = (address.to_string(), cert.to_string(), key.to_string());
    runtime().block_on(async move {
        let Some(identity) = ClientIdentity::from_parts(cert.into_bytes(), key.into_bytes()) else {
            return reply_out(Reply::<HostOut>::err(
                "that certificate and key are not a usable identity",
            ));
        };
        let Some(client) = dusk_core::tls::tls_client(&identity) else {
            return reply_out(Reply::<HostOut>::err(
                "that identity would not build a TLS client",
            ));
        };
        match serverinfo::query_https(&client, &address, port).await {
            Ok(info) => reply_out(Reply::ok(HostOut::from(info))),
            Err(err) => reply_out(Reply::<HostOut>::err(err.to_string())),
        }
    })
}

/// What size a host will stream at, for a client of a given screen.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ScreenOut {
    width: u32,
    height: u32,
    /// How many screens the stream can be switched between, if it said.
    displays: Option<u32>,
    /// Which OS it runs, if it named one Dusk knows.
    os: Option<String>,
}

/// Ask a host what size it will stream at for a screen this size.
///
/// The point of this for a remote *desktop* rather than a game: a host
/// streaming a virtual display answers with the size closest to the asker's
/// own screen that the display can do, so the stream arrives the shape of
/// the device rather than letterboxed into it. Pass the device's real pixel
/// size — on Apple hardware that is `nativeBounds`, not `bounds`.
///
/// Width and height of 0 mean "do not tell it anything", which gets whatever
/// the host would stream by default.
///
/// This asks the Dusk on the host, not Sunshine: a host without Dusk cannot
/// answer and this returns an error saying so.
///
/// # Safety
/// `address` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_host_screen(
    address: *const c_char,
    width: u32,
    height: u32,
) -> *mut c_char {
    let Some(address) = borrow(address) else {
        return std::ptr::null_mut();
    };
    let address = address.to_string();
    let screen = (width > 0 && height > 0).then_some((width, height));
    runtime().block_on(async move {
        match dusk_core::peer::display_size(&address, screen).await {
            Some(found) => reply_out(Reply::ok(ScreenOut {
                width: found.size.0,
                height: found.size.1,
                displays: found.displays,
                os: found.os.map(|os| {
                    serde_json::to_value(os)
                        .ok()
                        .and_then(|v| v.as_str().map(str::to_string))
                        .unwrap_or_default()
                }),
            })),
            None => reply_out(Reply::<ScreenOut>::err(
                "that machine did not say what size it would stream at; \
                 it may not be running Dusk, or may be too old to answer",
            )),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    /// Take a reply back as JSON and free it, as a caller must.
    fn taken(ptr: *mut c_char) -> Value {
        assert!(!ptr.is_null(), "the call rejected its own arguments");
        let json = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
        unsafe { dusk_string_free(ptr) };
        serde_json::from_str(&json).expect("a reply is JSON")
    }

    #[test]
    fn the_bridge_answers_and_strings_cross_intact() {
        let v = taken(dusk_version());
        assert_eq!(v["ok"], true);
        assert_eq!(v["value"], env!("CARGO_PKG_VERSION"));
    }

    #[test]
    fn an_identity_crosses_the_boundary_as_pem() {
        let name = CString::new("dusk-ffi-test").unwrap();
        let v = taken(unsafe { dusk_identity_generate(name.as_ptr()) });
        assert_eq!(v["ok"], true);
        let cert = v["value"]["certPem"].as_str().unwrap();
        let key = v["value"]["keyPem"].as_str().unwrap();
        // The id a host files the pairing under comes with it.
        let unique = v["value"]["uniqueId"].as_str().unwrap();
        assert_eq!(unique.len(), 16, "expected 16 hex characters");
        assert!(unique
            .chars()
            .all(|c| c.is_ascii_hexdigit() && !c.is_lowercase()));
        assert!(cert.starts_with("-----BEGIN CERTIFICATE-----"));
        assert!(key.contains("PRIVATE KEY"));
        // And it is the same identity core would have made: usable.
        assert!(
            ClientIdentity::from_parts(cert.as_bytes().to_vec(), key.as_bytes().to_vec()).is_some()
        );
    }

    #[test]
    fn a_null_argument_is_refused_rather_than_guessed_at() {
        assert!(unsafe { dusk_identity_generate(std::ptr::null()) }.is_null());
        assert!(unsafe { dusk_probe_host(std::ptr::null(), 47989) }.is_null());
    }

    #[test]
    fn asking_a_machine_with_no_dusk_is_an_error_reply() {
        // Nothing answers on the Dusk port at this address, which is the
        // ordinary case for a host that is up but not running Dusk.
        let addr = CString::new("127.0.0.2").unwrap();
        let v = taken(unsafe { dusk_host_screen(addr.as_ptr(), 2556, 1179) });
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().unwrap().contains("Dusk"));
    }

    #[test]
    fn a_wrong_pin_is_its_own_error() {
        // A reply carrying a kind keeps it alongside the words. The words
        // are for showing; the kind is for branching, because matching on
        // English breaks the moment the wording improves.
        let json = serde_json::to_string(&Reply::<()>::failed(
            "That PIN did not match. Try pairing again.",
            Some("wrongPin"),
        ))
        .unwrap();
        let v: Value = serde_json::from_str(&json).unwrap();
        assert_eq!(v["ok"], false);
        assert_eq!(v["kind"], "wrongPin");
        assert!(v["error"].as_str().unwrap().contains("PIN"));
    }

    #[test]
    fn an_ordinary_failure_carries_no_kind() {
        let json = serde_json::to_string(&Reply::<()>::err("the host is unreachable")).unwrap();
        let v: Value = serde_json::from_str(&json).unwrap();
        assert!(v.get("kind").is_none(), "kind must be absent, not null");
    }

    #[test]
    fn pairing_refuses_arguments_it_cannot_use() {
        let s = CString::new("x").unwrap();
        assert!(unsafe {
            dusk_pair(
                std::ptr::null(),
                47989,
                47984,
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
            )
        }
        .is_null());
    }

    #[test]
    fn pairing_an_unreachable_host_is_a_described_failure() {
        let addr = CString::new("127.0.0.1").unwrap();
        let s = CString::new("x").unwrap();
        let pin = CString::new("4821").unwrap();
        // Port 1: nothing listens, so this cannot reach the PIN step at all.
        let v = taken(unsafe {
            dusk_pair(
                addr.as_ptr(),
                1,
                1,
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
                s.as_ptr(),
                pin.as_ptr(),
            )
        });
        assert_eq!(v["ok"], false);
        // Unreachable is not a wrong PIN: one is worth retrying and the
        // other is not, and conflating them sends someone round a loop that
        // cannot work.
        assert!(v.get("kind").is_none(), "unreachable is not a wrong PIN");
        assert!(!v["error"].as_str().unwrap().is_empty());
    }

    #[test]
    fn freeing_null_is_allowed() {
        unsafe { dusk_string_free(std::ptr::null_mut()) };
    }

    /// Nothing is listening on this port, so the probe must come back as a
    /// reported failure rather than a crash or a null.
    #[test]
    fn an_unreachable_host_is_an_error_reply_not_a_crash() {
        let addr = CString::new("127.0.0.1").unwrap();
        let v = taken(unsafe { dusk_probe_host(addr.as_ptr(), 1) });
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().is_some_and(|e| !e.is_empty()));
    }

    #[test]
    fn a_tls_probe_with_a_nonsense_identity_says_so() {
        let addr = CString::new("127.0.0.1").unwrap();
        let bad = CString::new("not a certificate").unwrap();
        let v = taken(unsafe { dusk_probe_host_tls(addr.as_ptr(), 1, bad.as_ptr(), bad.as_ptr()) });
        assert_eq!(v["ok"], false);
        assert!(v["error"].as_str().unwrap().contains("usable identity"));
    }
}
