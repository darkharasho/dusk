//! The connecting side of pairing by certificate.
//!
//! When both machines are on your account, the connecting one sends the host
//! its certificate, signed for that host, and gets the host's certificate
//! back. No PIN is shown. Anything short of a reply that checks out falls
//! back to the PIN, so a host too old for this, or not one of yours, pairs as
//! it always has.
//!
//! What is here is the half that is the same on every machine: deciding
//! whether a reply is good, and waiting for a host that took the pairing
//! while it was busy. Recording the result is not — the desktop hands it to
//! moonlight-qt, and a client with no moonlight-qt writes its own store — so
//! that stays with whoever owns the identity. See `cert_pairing::client` in
//! the app crate for the desktop's half.

use std::future::Future;
use std::time::Duration;

use crate::account::keys::cert_reply_message;
use crate::account::Proof;
use crate::model::{Activity, PairingState};
use crate::peer::CertOutcome;
use crate::serverinfo;

/// How often to try again, while the client is open or the host is busy.
pub const RETRY_EVERY: Duration = Duration::from_secs(5);

/// How long to keep trying while another copy of the client is open.
pub const CLIENT_OPEN_WAIT: Duration = Duration::from_secs(120);

/// How long a host that is not hosting gets to finish pairing. It restarts
/// once its stream has ended, which it notices within a quarter of a minute
/// and takes about as long again to do.
const IDLE_WAIT: Duration = Duration::from_secs(120);

pub const SAVE_FAILED: &str = "This machine couldn't save the pairing. Try pairing again.";
pub const NOT_FINISHED: &str = "That machine hasn't finished pairing yet. Try again in a minute.";

/// The certificates both sides' tests pair with.
///
/// Not behind `cfg(test)`: the app crate's host-side tests write
/// [`SERVER_CERT`] to a throwaway `cacert.pem` and then assert on what was
/// read back, so the two crates have to agree on the exact bytes. Two string
/// constants is a cheaper way to guarantee that than a shared dev-dependency.
pub mod fixtures {
    pub const SERVER_CERT: &str =
        "-----BEGIN CERTIFICATE-----\nSERVER\n-----END CERTIFICATE-----\n";
    pub const CLIENT_CERT: &str =
        "-----BEGIN CERTIFICATE-----\nCLIENT\n-----END CERTIFICATE-----\n";
}

/// Check the host's reply: it has to name the host that was asked, and be
/// signed by one of your machines for this client's certificate and the
/// server certificate it carries. `verify` is asked about the exact message
/// expected. Gives the server certificate, the host's id and whether it is
/// ready, or `None` to fall back to the PIN.
pub async fn accept_reply<V, F>(
    own_cert: &str,
    device_id: &str,
    reply: CertOutcome,
    verify: V,
) -> Option<(String, String, bool)>
where
    V: FnOnce(Proof, Vec<u8>) -> F,
    F: Future<Output = bool>,
{
    let CertOutcome::Paired {
        server_cert,
        uniqueid,
        ready,
        proof,
    } = reply
    else {
        return None;
    };
    if uniqueid != device_id {
        eprintln!("dusk: a pairing reply named another host; using the PIN");
        return None;
    }
    if !verify(proof, cert_reply_message(own_cert, device_id, &server_cert)).await {
        eprintln!("dusk: a pairing reply did not check out; using the PIN");
        return None;
    }
    Some((server_cert, uniqueid, ready))
}

/// Wait for a host that recorded this machine while it was streaming to be
/// ready, which is when it reports this machine as paired. No deadline while
/// it is still hosting: that stream is someone's, and may run for hours.
pub async fn wait_until_paired(
    plain: &reqwest::Client,
    tls: &reqwest::Client,
    host: &str,
    http_port: u16,
    https_port: u16,
) -> Result<(), String> {
    let mut idle_since = tokio::time::Instant::now();
    loop {
        tokio::time::sleep(RETRY_EVERY).await;
        // Over TLS with this machine's certificate, `PairStatus` is the
        // answer. A host that does not trust it yet refuses it there, so
        // whether it is busy comes from the plain port.
        if let Ok(info) = serverinfo::query_https(tls, host, https_port).await {
            if info.pairing() == PairingState::Paired {
                return Ok(());
            }
        }
        let hosting = serverinfo::query_http(plain, host, http_port)
            .await
            .is_ok_and(|info| matches!(info.activity(), Activity::Hosting { .. }));
        if hosting {
            idle_since = tokio::time::Instant::now();
        } else if idle_since.elapsed() > IDLE_WAIT {
            return Err(NOT_FINISHED.into());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::fixtures::{CLIENT_CERT, SERVER_CERT};
    use super::*;
    use crate::account::keys::{verify, MachineKey};

    const OTHER_CERT: &str = "-----BEGIN CERTIFICATE-----\nOTHER\n-----END CERTIFICATE-----\n";

    fn reply(key: &MachineKey, signed_for: &str, uniqueid: &str) -> CertOutcome {
        CertOutcome::Paired {
            server_cert: SERVER_CERT.into(),
            uniqueid: uniqueid.into(),
            ready: true,
            proof: Proof {
                account: 42,
                machine: key.id.clone(),
                signature: key.sign(&cert_reply_message(signed_for, "HOST-ID", SERVER_CERT)),
            },
        }
    }

    /// Verifies against `key` alone, as the account's machine list would.
    fn by(key: &MachineKey) -> impl FnOnce(Proof, Vec<u8>) -> std::future::Ready<bool> {
        let public = key.public_hex();
        move |proof, message| std::future::ready(verify(&public, &message, &proof.signature))
    }

    #[tokio::test]
    async fn a_reply_signed_for_another_client_is_refused() {
        let key = MachineKey::generate().unwrap();
        let theirs = reply(&key, OTHER_CERT, "HOST-ID");
        assert_eq!(
            accept_reply(CLIENT_CERT, "HOST-ID", theirs, by(&key)).await,
            None
        );

        let ours = reply(&key, CLIENT_CERT, "HOST-ID");
        assert_eq!(
            accept_reply(CLIENT_CERT, "HOST-ID", ours, by(&key)).await,
            Some((SERVER_CERT.to_string(), "HOST-ID".to_string(), true))
        );
    }

    #[tokio::test]
    async fn a_reply_naming_another_host_is_refused() {
        let key = MachineKey::generate().unwrap();
        // Signed correctly, but for a host other than the one asked.
        let elsewhere = reply(&key, CLIENT_CERT, "OTHER-HOST");
        assert_eq!(
            accept_reply(CLIENT_CERT, "HOST-ID", elsewhere, |_, _| async { true }).await,
            None
        );
    }

    #[tokio::test]
    async fn anything_but_a_paired_reply_is_the_pin() {
        for outcome in [
            CertOutcome::NoPeer,
            CertOutcome::Declined("Dusk did not understand that request.".into()),
        ] {
            assert_eq!(
                accept_reply(CLIENT_CERT, "HOST-ID", outcome, |_, _| async { true }).await,
                None
            );
        }
    }
}
