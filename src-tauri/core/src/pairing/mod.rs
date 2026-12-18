//! Sunshine's own pairing handshake, as the connecting side speaks it.
//!
//! # Why this exists at all
//!
//! On the desktop, pairing is moonlight-qt's job: `Moonlight::pair` shells
//! out and moonlight-common-c does the work. A client with no moonlight-qt —
//! a phone — has nobody to delegate to, so the handshake has to live
//! somewhere Dusk can reach. That is here.
//!
//! This is not a new connection flow and not a reimplementation of the
//! streaming protocol. It is the client side of the pairing Sunshine already
//! implements, which the project accepts rather than reinvents. Nothing
//! about the algorithms, sizes or ordering is Dusk's choice.
//!
//! # The exchange
//!
//! Five requests to `/pair` on the plain port, then one on the TLS port:
//!
//! 1. `getservercert` — send a salt and this client's certificate, and get
//!    the host's certificate back. Both sides now derive a key from the salt
//!    and the PIN, and from here on a wrong PIN simply produces garbage.
//! 2. `clientchallenge` — send 16 encrypted random bytes. The host answers
//!    with its own challenge and a response it cannot yet be checked on.
//! 3. `serverchallengeresp` — answer the host's challenge. The host replies
//!    with its secret and a signature over it.
//! 4. Verify: the signature must check out against the certificate from step
//!    one, *and* the host's step-two response must now turn out to have been
//!    right. **This is where a wrong PIN is caught** — not earlier.
//! 5. `clientpairingsecret` — send this client's secret and a signature over
//!    it, which is what proves this client holds the key for the certificate
//!    the host has been storing.
//! 6. `pairchallenge` over TLS — the host confirms it will now talk to this
//!    certificate, which is the only step that proves the pairing took.
//!
//! The PIN does not travel. It is typed on the host and mixed into a key on
//! both sides, so a listener sees a salt and ciphertext and never a secret.

pub mod certs;
pub mod crypto;

use std::time::Duration;

use crate::hex::{hex, unhex};
use crate::identity::ClientIdentity;
use crate::serverinfo;
use crypto::HashAlgo;

/// Each request's own budget, once the exchange is under way.
///
/// Every step after the first is machine-to-machine and answers at once, so
/// twenty seconds is generous for them and short enough that a host which
/// stopped answering mid-handshake is noticed.
const STEP_TIMEOUT: Duration = Duration::from_secs(20);

/// What the *first* request gets, because it is the one that waits.
///
/// `getservercert` does not return until the PIN has been entered on the
/// host, so its budget is not a network timeout at all — it is how long
/// someone has to walk to the other machine and type four digits. Twenty
/// seconds was not enough: a live run timed out with the request still
/// waiting, which reads as an unreachable host and is nothing of the kind.
///
/// [`crate::peer::PAIR_TIMEOUT`] is already this number, documented as
/// exactly this, and shared so the two halves of Dusk cannot drift apart on
/// how long a person gets.
const PIN_TIMEOUT: Duration = crate::peer::PAIR_TIMEOUT;

/// What Sunshine answers a step it accepted.
const PAIRED_OK: &str = "1";

#[derive(Debug)]
pub enum PairError {
    /// The host could not be reached, or stopped answering mid-handshake.
    Unreachable(String),
    /// The host answered, but not with what this step needs.
    Answered(String),
    /// The PIN was wrong. Distinguished from every other failure because it
    /// is the only one worth offering to retry.
    WrongPin,
    /// A certificate or key problem on either side.
    Certificate(certs::CertError),
    /// The host declined to pair, in its own words.
    Declined(String),
}

impl std::fmt::Display for PairError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PairError::Unreachable(why) => write!(f, "{why}"),
            PairError::Answered(why) => write!(f, "{why}"),
            PairError::WrongPin => f.write_str("That PIN did not match. Try pairing again."),
            PairError::Certificate(err) => write!(f, "{err}"),
            PairError::Declined(why) => write!(f, "{why}"),
        }
    }
}

impl std::error::Error for PairError {}

impl From<certs::CertError> for PairError {
    fn from(err: certs::CertError) -> Self {
        PairError::Certificate(err)
    }
}

/// What a completed pairing leaves behind.
pub struct Paired {
    /// The host's certificate, as PEM. Kept so later probes can pin it and
    /// notice a host that has minted a new one.
    pub server_cert_pem: String,
}

/// Where the host is, and on which ports.
///
/// The two ports travel together because the handshake needs both: five
/// steps on the plain port and the confirming one on the TLS port.
pub struct HostAddress<'a> {
    pub address: &'a str,
    pub http_port: u16,
    pub https_port: u16,
}

/// Who this client says it is.
///
/// `unique_id` is the id the host files the pairing under, and must be the
/// same one used for every later request — Sunshine keys its paired-client
/// list on it. `device_name` is what the host shows the person approving.
pub struct ClientInfo<'a> {
    pub unique_id: &'a str,
    pub device_name: &'a str,
}

/// Pair with the host at `address`.
///
/// `plain` is an ordinary client for the GameStream port; the TLS client for
/// the last step is built here from `identity`, because it has to be the one
/// presenting the certificate just paired.
///
/// The PIN must already be on its way to the host: Sunshine refuses a PIN
/// nobody is waiting on, so the caller shows or submits it and calls this.
pub async fn pair(
    plain: &reqwest::Client,
    host: HostAddress<'_>,
    identity: &ClientIdentity,
    who: ClientInfo<'_>,
    pin: &str,
    algo: HashAlgo,
) -> Result<Paired, PairError> {
    let HostAddress {
        address,
        http_port,
        https_port,
    } = host;
    let client_cert = certs::parse_pem(&identity.cert_pem)?;
    let salt = random_16()?;
    let key = crypto::aes_key(&salt, pin, algo);

    // ---- 1. our certificate for theirs
    let server_cert_pem = {
        let fields = first_step(
            plain,
            address,
            http_port,
            &who,
            &[
                ("phrase", "getservercert"),
                ("salt", &hex(&salt)),
                ("clientcert", &hex(&identity.cert_pem)),
            ],
        )
        .await?;
        accepted(&fields)?;
        let plaincert = fields
            .get("plaincert")
            .ok_or_else(|| PairError::Answered("the host sent no certificate".into()))?;
        let bytes = unhex(plaincert)
            .ok_or_else(|| PairError::Answered("the host's certificate was not hex".into()))?;
        String::from_utf8(bytes)
            .map_err(|_| PairError::Answered("the host's certificate was not text".into()))?
    };
    let server_cert = certs::parse_pem(server_cert_pem.as_bytes())?;

    // ---- 2. our challenge
    let client_challenge = random_16()?;
    let server_reply = {
        let fields = step(
            plain,
            address,
            http_port,
            &who,
            &[(
                "clientchallenge",
                &hex(&crypto::ecb_encrypt(&key, &client_challenge)),
            )],
        )
        .await?;
        accepted(&fields)?;
        decrypted(&fields, "challengeresponse", &key)?
    };
    // The reply is the host's response hash followed by its own challenge.
    // A wrong PIN makes this garbage, but garbage of the right *length*, so
    // nothing can be concluded yet.
    if server_reply.len() < algo.digest_len() + 16 {
        return Err(PairError::Answered(
            "the host's challenge reply was too short to read".into(),
        ));
    }
    let (server_response, rest) = server_reply.split_at(algo.digest_len());
    let server_challenge = &rest[..16];

    // ---- 3. their challenge, answered
    let client_secret = random_16()?;
    let pairing_secret = {
        let answer = crypto::challenge_response(
            server_challenge,
            &client_cert.signature,
            &client_secret,
            algo,
        );
        let fields = step(
            plain,
            address,
            http_port,
            &who,
            &[(
                "serverchallengeresp",
                &hex(&crypto::ecb_encrypt(&key, &answer)),
            )],
        )
        .await?;
        accepted(&fields)?;
        let hexed = fields
            .get("pairingsecret")
            .ok_or_else(|| PairError::Answered("the host sent no pairing secret".into()))?;
        unhex(hexed)
            .ok_or_else(|| PairError::Answered("the host's pairing secret was not hex".into()))?
    };
    if pairing_secret.len() < 16 {
        return Err(PairError::Answered(
            "the host's pairing secret was too short to read".into(),
        ));
    }
    let (server_secret, server_signature) = pairing_secret.split_at(16);

    // ---- 4. is the host who it said, and was the PIN right?
    //
    // Signature first. A wrong PIN cannot be told from a wrong host until
    // the signature is checked, and reporting "wrong PIN" for a host that is
    // not what it claimed would send someone round a loop that cannot work.
    certs::verify_server_signature(&server_cert, server_secret, server_signature)?;

    let expected = crypto::expected_server_response(
        &client_challenge,
        &server_cert.signature,
        server_secret,
        algo,
    );
    if expected != server_response {
        // The host proved who it is, so the only thing left that can differ
        // is the key — and the only input to that is the PIN.
        return Err(PairError::WrongPin);
    }

    // ---- 5. prove we hold the key for the certificate it stored
    {
        let signature = certs::sign_with_identity(identity, &client_secret)?;
        let mut secret = client_secret.to_vec();
        secret.extend_from_slice(&signature);
        let fields = step(
            plain,
            address,
            http_port,
            &who,
            &[("clientpairingsecret", &hex(&secret))],
        )
        .await?;
        accepted(&fields)?;
    }

    // ---- 6. and confirm over TLS, which is the only proof it took
    {
        let tls = crate::tls::tls_client(identity).ok_or_else(|| {
            PairError::Certificate(certs::CertError::UnsupportedKey(
                "this identity would not build a TLS client".into(),
            ))
        })?;
        let fields = step_on(
            &tls,
            "https",
            address,
            https_port,
            &who,
            &[("phrase", "pairchallenge")],
            STEP_TIMEOUT,
        )
        .await?;
        accepted(&fields)?;
    }

    Ok(Paired { server_cert_pem })
}

// ----------------------------------------------------------------- plumbing

/// One request to `/pair` on the plain port.
async fn step(
    client: &reqwest::Client,
    address: &str,
    port: u16,
    who: &ClientInfo<'_>,
    params: &[(&str, &str)],
) -> Result<std::collections::HashMap<String, String>, PairError> {
    step_on(client, "http", address, port, who, params, STEP_TIMEOUT).await
}

/// The first request, which waits on a person rather than on a network.
async fn first_step(
    client: &reqwest::Client,
    address: &str,
    port: u16,
    who: &ClientInfo<'_>,
    params: &[(&str, &str)],
) -> Result<std::collections::HashMap<String, String>, PairError> {
    step_on(client, "http", address, port, who, params, PIN_TIMEOUT).await
}

#[allow(clippy::too_many_arguments)]
async fn step_on(
    client: &reqwest::Client,
    scheme: &str,
    address: &str,
    port: u16,
    who: &ClientInfo<'_>,
    params: &[(&str, &str)],
    budget: Duration,
) -> Result<std::collections::HashMap<String, String>, PairError> {
    let authority = serverinfo::with_port(address, port);
    let mut url = format!("{scheme}://{authority}/pair?");
    // `uniqueid` keys the host's record of this client and `uuid` is a
    // per-request nonce, which is how moonlight-qt sends them.
    let uuid = hex(&random_16()?);
    for (key, value) in [
        ("uniqueid", who.unique_id),
        ("uuid", &uuid),
        ("devicename", who.device_name),
        ("updateState", "1"),
    ] {
        url.push_str(&format!("{key}={}&", urlencode(value)));
    }
    for (key, value) in params {
        url.push_str(&format!("{key}={}&", urlencode(value)));
    }
    url.pop();

    let response = client
        .get(&url)
        .timeout(budget)
        .send()
        .await
        .map_err(|e| PairError::Unreachable(serverinfo::describe(&e)))?;
    if !response.status().is_success() {
        return Err(PairError::Answered(format!(
            "the host answered {} to a pairing request",
            response.status()
        )));
    }
    let body = response
        .text()
        .await
        .map_err(|e| PairError::Answered(serverinfo::describe(&e)))?;
    let (_status, fields) = serverinfo::parse(&body).map_err(PairError::Answered)?;
    Ok(fields)
}

/// Whether the host said it took the step.
fn accepted(fields: &std::collections::HashMap<String, String>) -> Result<(), PairError> {
    match fields.get("paired").map(String::as_str) {
        Some(PAIRED_OK) => Ok(()),
        // Sunshine says so in words when it declines outright — a pairing
        // already in flight, or one nobody approved.
        _ => Err(PairError::Declined(
            fields
                .get("statusmessage")
                .cloned()
                .unwrap_or_else(|| "the host would not pair".into()),
        )),
    }
}

/// Pull a hex field and decrypt it.
fn decrypted(
    fields: &std::collections::HashMap<String, String>,
    key_name: &str,
    key: &[u8; 16],
) -> Result<Vec<u8>, PairError> {
    let hexed = fields
        .get(key_name)
        .ok_or_else(|| PairError::Answered(format!("the host sent no {key_name}")))?;
    let bytes =
        unhex(hexed).ok_or_else(|| PairError::Answered(format!("{key_name} was not hex")))?;
    crypto::ecb_decrypt(key, &bytes)
        .ok_or_else(|| PairError::Answered(format!("{key_name} was not whole blocks")))
}

fn random_16() -> Result<[u8; 16], PairError> {
    let mut out = [0u8; 16];
    getrandom::getrandom(&mut out)
        .map_err(|e| PairError::Answered(format!("the system would not supply randomness: {e}")))?;
    Ok(out)
}

/// Percent-encode a query value.
///
/// Hand-rolled because the only values that need it are a device name and
/// hex, and pulling in a URL crate for that is more surface than it is worth.
fn urlencode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(*byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn fields(pairs: &[(&str, &str)]) -> HashMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect()
    }

    /// The first request waits on a person, not a network. Giving it the
    /// same budget as the rest meant twenty seconds to walk to another
    /// machine and type four digits — and a live run duly timed out with
    /// the request still waiting, which reads as an unreachable host.
    #[test]
    fn the_request_that_waits_for_a_person_gets_far_longer_than_the_rest() {
        assert!(
            PIN_TIMEOUT >= Duration::from_secs(120),
            "a person needs time to reach the other machine"
        );
        assert!(PIN_TIMEOUT > STEP_TIMEOUT * 4);
        // Shared with the client's own pairing budget so the two halves of
        // Dusk cannot drift apart on how long someone gets.
        assert_eq!(PIN_TIMEOUT, crate::peer::PAIR_TIMEOUT);
    }

    #[test]
    fn a_host_that_took_the_step_is_accepted() {
        assert!(accepted(&fields(&[("paired", "1")])).is_ok());
    }

    #[test]
    fn a_refusal_is_reported_in_the_hosts_own_words() {
        let err = accepted(&fields(&[
            ("paired", "0"),
            ("statusmessage", "Pairing already in progress"),
        ]))
        .unwrap_err();
        assert!(matches!(&err, PairError::Declined(why) if why == "Pairing already in progress"));
    }

    #[test]
    fn a_refusal_without_words_still_says_something_useful() {
        let err = accepted(&fields(&[("paired", "0")])).unwrap_err();
        assert!(matches!(err, PairError::Declined(_)));
        assert!(!err.to_string().is_empty());
    }

    #[test]
    fn a_missing_field_is_an_answer_not_a_crash() {
        let key = [1u8; 16];
        assert!(matches!(
            decrypted(&fields(&[]), "challengeresponse", &key),
            Err(PairError::Answered(_))
        ));
        assert!(matches!(
            decrypted(
                &fields(&[("challengeresponse", "zz")]),
                "challengeresponse",
                &key
            ),
            Err(PairError::Answered(_))
        ));
    }

    #[test]
    fn a_field_the_key_cannot_open_is_an_answer_not_a_crash() {
        let key = [1u8; 16];
        // Valid hex, but not a whole number of blocks.
        assert!(matches!(
            decrypted(
                &fields(&[("challengeresponse", "aabb")]),
                "challengeresponse",
                &key
            ),
            Err(PairError::Answered(_))
        ));
    }

    /// A device name is whatever the person called their phone, so it has to
    /// survive spaces and punctuation in a query string.
    #[test]
    fn a_device_name_is_encoded_for_a_url() {
        assert_eq!(urlencode("Michael's iPhone"), "Michael%27s%20iPhone");
        assert_eq!(urlencode("plain-name_1.0~"), "plain-name_1.0~");
        assert_eq!(urlencode("a&b=c"), "a%26b%3Dc");
    }

    #[test]
    fn hex_round_trips_through_the_wire_format() {
        let bytes = [0x00u8, 0x0f, 0xff, 0x5a];
        assert_eq!(unhex(&hex(&bytes)).unwrap(), bytes.to_vec());
        // Sunshine sometimes answers in uppercase.
        assert_eq!(unhex("AABB").unwrap(), vec![0xAA, 0xBB]);
        assert!(unhex("abc").is_none(), "odd length is not hex");
    }

    /// The whole point of the PIN never travelling: it appears in no request.
    #[test]
    fn the_pin_is_not_in_what_goes_over_the_wire() {
        let salt = [1u8; 16];
        let pin = "4821";
        let key = crypto::aes_key(&salt, pin, HashAlgo::Sha256);
        let sealed = hex(&crypto::ecb_encrypt(&key, &[2u8; 16]));
        assert!(!hex(&salt).contains(pin));
        assert!(!sealed.contains(pin));
    }
}
