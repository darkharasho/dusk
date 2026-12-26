//! The connecting side of pairing by certificate.
//!
//! When both machines are on your account, this one sends the host its
//! certificate, signed for that host, and gets the host's certificate back.
//! Dusk then has the client record the host as paired, and no PIN is shown.
//! Anything short of a reply that checks out falls back to the PIN, so a
//! host too old for this, or not one of yours, pairs as it always has.

use std::sync::Arc;

use crate::account::keys::cert_request_message;
use crate::account::Proof;
use crate::moonlight::cli::MoonlightError;
use crate::moonlight::Moonlight;
use crate::peer::{CertOutcome, Message};
use crate::serverinfo;
use crate::state::AppState;

// Deciding whether a reply is good, and waiting out a host that took the
// pairing while it was busy, are the same on every machine and live in
// `dusk_core::cert_pairing`. What stays here is what only a desktop can do:
// read moonlight-qt's identity and hand the result back to it.
use dusk_core::cert_pairing::{
    accept_reply, wait_until_paired, CLIENT_OPEN_WAIT, NOT_FINISHED, RETRY_EVERY, SAVE_FAILED,
};

/// Pair with the host behind `device_id` by certificate.
///
/// `Ok(true)` when both halves are done. `Ok(false)` when it was not tried
/// or the host would not, and the PIN should be used instead. `Err` when
/// the host has paired this machine but this machine could not finish its
/// half. `on_client_open` runs if a stream window here has to close before
/// this machine can finish. `on_waiting_for_host` runs if the host is busy
/// streaming and will finish once it is free.
pub async fn pair(
    state: &Arc<AppState>,
    address: &str,
    device_id: &str,
    on_client_open: impl FnOnce(),
    on_waiting_for_host: impl FnOnce(),
) -> Result<bool, String> {
    let Some(uniqueid) = crate::registry::unique_id_of(device_id) else {
        return Ok(false);
    };
    let Some((name, http_port, https_port)) = device(state, device_id).await else {
        return Ok(false);
    };
    let Some(client) = state.moonlight.as_ref() else {
        return Ok(false);
    };
    if !client.supports_add_host().await {
        return Ok(false);
    }
    let Some(identity) = crate::moonlight::identity::load(Some(client)) else {
        return Ok(false);
    };
    let Ok(own_cert) = String::from_utf8(identity.cert_pem.clone()) else {
        return Ok(false);
    };
    let Some(proof) = state
        .account
        .sign(&cert_request_message(&own_cert, uniqueid))
        .await
    else {
        return Ok(false);
    };

    let host = crate::peer::host_part(address);
    let request = Message::PairCert {
        name: crate::peer::host_name(),
        cert: own_cert.clone(),
        proof,
    };
    let reply = crate::peer::ask_cert(host, request).await;
    if let CertOutcome::Declined(reason) = &reply {
        eprintln!("dusk: {host} would not pair by certificate ({reason}); using the PIN");
    }
    let vouches = |proof: Proof, message: Vec<u8>| async move {
        state
            .account
            .vouches_for(&state.http, &proof, &message)
            .await
    };
    let Some((server_cert, uniqueid, ready)) =
        accept_reply(&own_cert, uniqueid, reply, vouches).await
    else {
        return Ok(false);
    };

    let at = serverinfo::with_port(address, http_port);
    record(client, &at, &uniqueid, &name, &server_cert, on_client_open).await?;

    if !ready {
        on_waiting_for_host();
        let tls = crate::state::tls_client(&identity).ok_or(NOT_FINISHED)?;
        wait_until_paired(&state.http, &tls, host, http_port, https_port).await?;
    }
    Ok(true)
}

/// The name and ports the grid has for a device.
async fn device(state: &Arc<AppState>, id: &str) -> Option<(String, u16, u16)> {
    let registry = state.registry.read().await;
    registry
        .devices()
        .into_iter()
        .find(|d| d.id == id)
        .map(|d| (d.name, d.http_port, d.https_port))
}

/// Have the client record the host as paired. A client that is open holds
/// its settings, so this waits a while for it to close, saying so through
/// `on_client_open` the first time.
async fn record(
    client: &Moonlight,
    address: &str,
    uniqueid: &str,
    name: &str,
    server_cert: &str,
    on_client_open: impl FnOnce(),
) -> Result<(), String> {
    let deadline = tokio::time::Instant::now() + CLIENT_OPEN_WAIT;
    let mut on_client_open = Some(on_client_open);
    loop {
        match client.add_host(address, uniqueid, name, server_cert).await {
            Ok(()) => return Ok(()),
            Err(MoonlightError::ClientOpen) if tokio::time::Instant::now() < deadline => {
                if let Some(f) = on_client_open.take() {
                    f();
                }
                tokio::time::sleep(RETRY_EVERY).await;
            }
            Err(err @ MoonlightError::ClientOpen) => return Err(err.to_string()),
            Err(err) => {
                eprintln!("dusk: the client could not record {name} as paired: {err}");
                return Err(SAVE_FAILED.into());
            }
        }
    }
}
