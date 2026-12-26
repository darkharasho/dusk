//! The client identity a host binds a pairing to.
//!
//! A PEM certificate and its private key, plus the checks that decide a pair
//! of blobs is usable. *Where* they come from is platform work and stays in
//! the app crate: on the desktop Dusk reads moonlight-qt's QSettings store
//! (see `moonlight::identity`), which is a plist on macOS, an INI file on
//! Linux and the registry on Windows. A client with no moonlight-qt to read
//! — a phone, say — mints its own and keeps it, and needs none of that.
//!
//! What has to be shared is this type and `from_parts`: the host binds a
//! pairing to exactly these bytes, so both the reading and the minting path
//! must agree on what counts as an identity.

/// A PEM certificate and its private key.
#[derive(Clone, PartialEq, Eq)]
pub struct ClientIdentity {
    pub cert_pem: Vec<u8>,
    pub key_pem: Vec<u8>,
}

impl std::fmt::Debug for ClientIdentity {
    /// Hand-written so a stray `{:?}` cannot put a private key in a log.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ClientIdentity")
            .field("cert_pem", &format_args!("{} bytes", self.cert_pem.len()))
            .field("key_pem", &"<redacted>")
            .finish()
    }
}

impl ClientIdentity {
    /// Mint a fresh identity for a client that has no moonlight-qt to borrow
    /// one from.
    ///
    /// `common_name` is what the certificate calls itself. Nothing checks it
    /// — the host pins the whole certificate at pairing, not its name — but a
    /// recognisable one makes a host's paired-client list readable.
    ///
    /// Minting is not re-pairing: a client that mints a second identity is a
    /// second client as far as every host is concerned, and has to pair
    /// again. So this is called once and the result kept, which is the
    /// caller's job because only the caller knows what counts as safe
    /// storage on its platform.
    pub fn generate(common_name: &str) -> Result<Self, String> {
        let minted = rcgen::generate_simple_self_signed(vec![common_name.to_string()])
            .map_err(|err| format!("could not mint a client certificate: {err}"))?;
        Self::from_parts(
            minted.cert.pem().into_bytes(),
            minted.key_pair.serialize_pem().into_bytes(),
        )
        .ok_or_else(|| "a freshly minted certificate did not look like one".to_string())
    }

    pub fn from_parts(cert: Vec<u8>, key: Vec<u8>) -> Option<Self> {
        // A half-written store is worse than no store: it would produce a TLS
        // client that fails every handshake rather than falling back to the
        // plain-HTTP probe.
        if !starts_with_pem(&cert, b"-----BEGIN CERTIFICATE-----") {
            return None;
        }
        if !looks_like_private_key(&key) {
            return None;
        }
        Some(Self {
            cert_pem: cert,
            key_pem: key,
        })
    }
}

fn starts_with_pem(bytes: &[u8], header: &[u8]) -> bool {
    let start = bytes
        .iter()
        .position(|b| !b.is_ascii_whitespace())
        .unwrap_or(bytes.len());
    bytes[start..].starts_with(header)
}

/// Moonlight has written both `PRIVATE KEY` and `RSA PRIVATE KEY` over its
/// lifetime depending on the OpenSSL it was built against.
fn looks_like_private_key(bytes: &[u8]) -> bool {
    starts_with_pem(bytes, b"-----BEGIN PRIVATE KEY-----")
        || starts_with_pem(bytes, b"-----BEGIN RSA PRIVATE KEY-----")
        || starts_with_pem(bytes, b"-----BEGIN EC PRIVATE KEY-----")
}

#[cfg(test)]
mod tests {
    use super::*;

    const CERT: &[u8] = b"-----BEGIN CERTIFICATE-----\nabc\n-----END CERTIFICATE-----\n";
    const KEY: &[u8] = b"-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----\n";

    #[test]
    fn a_matched_pair_is_an_identity() {
        assert!(ClientIdentity::from_parts(CERT.to_vec(), KEY.to_vec()).is_some());
    }

    #[test]
    fn a_half_written_store_is_no_identity() {
        assert!(ClientIdentity::from_parts(CERT.to_vec(), b"".to_vec()).is_none());
        assert!(ClientIdentity::from_parts(b"".to_vec(), KEY.to_vec()).is_none());
    }

    #[test]
    fn leading_whitespace_does_not_hide_a_header() {
        let padded = [b"\n\n  ".as_slice(), CERT].concat();
        assert!(ClientIdentity::from_parts(padded, KEY.to_vec()).is_some());
    }

    #[test]
    fn a_minted_identity_is_usable_and_builds_a_tls_client() {
        let id = ClientIdentity::generate("dusk-test").expect("a minted identity");
        // Round-trips the same checks a borrowed identity faces...
        assert!(ClientIdentity::from_parts(id.cert_pem.clone(), id.key_pem.clone()).is_some());
        // ...and rustls accepts it, which is the thing that actually matters:
        // a certificate that parses but will not load is useless.
        assert!(crate::tls::tls_client(&id).is_some());
    }

    #[test]
    fn every_minted_identity_is_a_different_client() {
        // Minting twice means pairing twice. Worth asserting, because a
        // caller that re-mints on each launch would silently lose pairing.
        let a = ClientIdentity::generate("dusk-test").unwrap();
        let b = ClientIdentity::generate("dusk-test").unwrap();
        assert_ne!(a.cert_pem, b.cert_pem);
    }

    #[test]
    fn the_private_key_stays_out_of_debug_output() {
        let id = ClientIdentity::from_parts(CERT.to_vec(), KEY.to_vec()).unwrap();
        let shown = format!("{id:?}");
        assert!(shown.contains("<redacted>"));
        assert!(!shown.contains("BEGIN PRIVATE KEY"));
    }
}
