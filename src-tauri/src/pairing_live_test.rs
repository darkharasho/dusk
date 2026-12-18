//! Pair with a real Sunshine, end to end.
//!
//! `DUSK_TEST_PAIR_HOST=127.0.0.1 cargo test -p dusk --lib -- --ignored pairs_with_a_real_host`
//!
//! Ignored by default and gated on the variable, because it needs Sunshine
//! running *and* Dusk's own web-UI credentials in the keystore — this drives
//! both halves, the connecting client and the PIN the host is waiting for.
//!
//! # What it changes
//!
//! It leaves a paired client on that host, named below so it is obvious
//! where it came from and safe to remove. That is the point: a pairing that
//! is not recorded has not been proved.
//!
//! It lives in the app crate rather than in `dusk-core` because only this
//! crate can submit the PIN: `SunshineApi` and the keystore are host-side.

use std::sync::Arc;
use std::time::Duration;

use dusk_core::identity::ClientIdentity;
use dusk_core::pairing::{self, crypto::HashAlgo, ClientInfo, HostAddress};

use crate::sunshine::{CredentialStore, SunshineApi};

/// What the host will list this pairing under.
const DEVICE_NAME: &str = "Dusk pairing test";

/// Sunshine's web UI, which is where the PIN goes.
const API_PORT: u16 = 47990;

#[tokio::test]
#[ignore]
async fn pairs_with_a_real_host() {
    let Ok(address) = std::env::var("DUSK_TEST_PAIR_HOST") else {
        eprintln!("skipping: set DUSK_TEST_PAIR_HOST to a Sunshine host Dusk has credentials for");
        return;
    };

    let store = CredentialStore::default();
    let Some(credentials) = store.load().await else {
        eprintln!("skipping: no Sunshine credentials in the keystore on this machine");
        return;
    };
    let api = SunshineApi::new(API_PORT).expect("a Sunshine API client");

    // A fresh identity, so this proves pairing from nothing — which is the
    // state a phone is in on first run.
    let identity = ClientIdentity::generate("dusk-pairing-test").expect("a minted identity");
    let unique_id = dusk_core::hex::hex(&[0xD0, 0x5C, 0x7E, 0x51, 0xAA, 0xBB, 0xCC, 0xDD]);
    let pin = "4821";

    let plain = dusk_core::tls::plain_client().expect("a plain client");

    // Which hash the host wants comes from its own version, so ask rather
    // than assume: a wrong choice fails at the first comparison with nothing
    // useful to say.
    let info = dusk_core::serverinfo::query_http(&plain, &address, 47989)
        .await
        .expect("the host answers serverinfo");
    let algo = HashAlgo::for_app_version(info.fields.get("appversion").map(String::as_str));
    eprintln!(
        "host {address} is appversion {:?}, hashing with {algo:?}",
        info.fields.get("appversion")
    );

    // The handshake blocks at step one until the PIN is entered on the host,
    // so the two have to run together.
    let pairing = {
        let identity = identity.clone();
        let address = address.clone();
        tokio::spawn(async move {
            pairing::pair(
                &plain,
                HostAddress {
                    address: &address,
                    http_port: 47989,
                    https_port: 47984,
                },
                &identity,
                ClientInfo {
                    unique_id: &unique_id,
                    device_name: DEVICE_NAME,
                },
                pin,
                algo,
            )
            .await
        })
    };

    // Sunshine lists nothing to pair with until the client's first request
    // has landed, so this retries — the same reason `peer::enter_pin` does.
    let submitted = {
        let api = Arc::new(api);
        let credentials = credentials.clone();
        let api_for_pin = api.clone();
        tokio::spawn(async move {
            for attempt in 1..=20 {
                match api_for_pin
                    .submit_pin(&credentials, pin, DEVICE_NAME, None)
                    .await
                {
                    Ok(()) => return Ok(()),
                    Err(err) if attempt == 20 => return Err(err.to_string()),
                    Err(_) => tokio::time::sleep(Duration::from_millis(500)).await,
                }
            }
            Err("the host never showed a waiting pairing".to_string())
        })
    };

    let pin_result = submitted.await.expect("the PIN task did not panic");
    let pair_result = pairing.await.expect("the pairing task did not panic");

    if let Err(why) = &pin_result {
        eprintln!("note: submitting the PIN reported: {why}");
    }

    let paired = match pair_result {
        Ok(paired) => paired,
        Err(err) => panic!("pairing failed: {err}"),
    };
    assert!(
        paired.server_cert_pem.contains("BEGIN CERTIFICATE"),
        "the host's certificate did not come back as PEM"
    );

    // The real proof: the host now answers this certificate as paired. A
    // `paired=1` on the last step is the host's claim; this is the check.
    let tls = dusk_core::tls::tls_client(&identity).expect("a TLS client for the new identity");
    let after = dusk_core::serverinfo::query_https(&tls, &address, 47984)
        .await
        .expect("the host answers over TLS");
    assert_eq!(
        after.pairing(),
        dusk_core::model::PairingState::Paired,
        "the host does not consider this client paired"
    );
    eprintln!(
        "paired with {} ({})",
        after.hostname().unwrap_or("?"),
        after.unique_id().unwrap_or("?")
    );
    eprintln!("remove \"{DEVICE_NAME}\" from that host's paired clients when you are done");
}

/// Submit a PIN to this machine's Sunshine, and nothing else.
///
/// `DUSK_SUBMIT_PIN=4821 cargo test -p dusk --lib -- --ignored submits_a_pin`
///
/// Exists so a pairing driven from *outside* this crate — the Swift bridge's
/// live test — can be run unattended. Only this crate can read the host's
/// web-UI credentials, and the stored form is not something to re-parse in a
/// shell script: `CredentialStore` already knows it.
#[tokio::test]
#[ignore]
async fn submits_a_pin() {
    let Ok(pin) = std::env::var("DUSK_SUBMIT_PIN") else {
        eprintln!("skipping: set DUSK_SUBMIT_PIN to the PIN being waited on");
        return;
    };
    let name = std::env::var("DUSK_SUBMIT_NAME").unwrap_or_else(|_| DEVICE_NAME.to_string());

    let Some(credentials) = CredentialStore::default().load().await else {
        eprintln!("skipping: no Sunshine credentials in the keystore on this machine");
        return;
    };
    let api = SunshineApi::new(API_PORT).expect("a Sunshine API client");

    // Sunshine lists nothing to pair with until the client's first request
    // has landed, so this retries — the same reason `peer::enter_pin` does.
    for attempt in 1..=30 {
        match api.submit_pin(&credentials, &pin, &name, None).await {
            Ok(()) => {
                eprintln!("submitted {pin} on attempt {attempt}");
                return;
            }
            Err(err) if attempt == 30 => panic!("never accepted: {err}"),
            Err(_) => tokio::time::sleep(Duration::from_millis(500)).await,
        }
    }
}
