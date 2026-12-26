//! Taking certificates apart, and signing with one.
//!
//! The pairing hash covers each certificate's *signature bytes*, and the
//! host's final reply is signed by the certificate it sent in step one. So
//! both certificates have to be parsed properly rather than pattern-matched,
//! and this client has to be able to sign with its own key.

use x509_parser::prelude::*;

use crate::identity::ClientIdentity;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CertError {
    Unparseable(String),
    /// The key is of a kind this build cannot sign with. Reported rather
    /// than guessed at, because the alternative is a pairing that fails at
    /// the host with nothing to say about why.
    UnsupportedKey(String),
    SigningFailed(String),
}

impl std::fmt::Display for CertError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            CertError::Unparseable(why) => write!(f, "that certificate could not be read: {why}"),
            CertError::UnsupportedKey(why) => write!(f, "{why}"),
            CertError::SigningFailed(why) => write!(f, "could not sign the pairing secret: {why}"),
        }
    }
}

impl std::error::Error for CertError {}

/// A certificate, as the handshake needs to see it.
pub struct Parsed {
    /// The outer `signatureValue` — what both pairing hashes cover.
    pub signature: Vec<u8>,
    /// The `subjectPublicKey` bits, which for an RSA key is the PKCS#1
    /// `RSAPublicKey` DER that ring wants for verification.
    pub public_key: Vec<u8>,
    pub is_rsa: bool,
}

/// Parse a PEM certificate.
pub fn parse_pem(pem: &[u8]) -> Result<Parsed, CertError> {
    let (_, block) =
        x509_parser::pem::parse_x509_pem(pem).map_err(|e| CertError::Unparseable(e.to_string()))?;
    parse_der(&block.contents)
}

/// Parse a DER certificate.
pub fn parse_der(der: &[u8]) -> Result<Parsed, CertError> {
    let (_, cert) =
        X509Certificate::from_der(der).map_err(|e| CertError::Unparseable(e.to_string()))?;
    let spki = cert.public_key();
    Ok(Parsed {
        signature: cert.signature_value.data.to_vec(),
        public_key: spki.subject_public_key.data.to_vec(),
        is_rsa: spki.algorithm.algorithm == oid_registry::OID_PKCS1_RSAENCRYPTION,
    })
}

/// Check the host's signature over its pairing secret.
///
/// The host signs with the certificate it sent in step one, so a reply that
/// verifies proves the whole exchange was with the holder of that
/// certificate — not with something that merely relayed it.
pub fn verify_server_signature(
    server_cert: &Parsed,
    signed: &[u8],
    signature: &[u8],
) -> Result<(), CertError> {
    use ring::signature;

    if !server_cert.is_rsa {
        // Sunshine's own certificate is RSA. One that is not would be worth
        // knowing about rather than silently failing a comparison.
        return Err(CertError::UnsupportedKey(
            "that host's certificate is not RSA, which this build cannot check".into(),
        ));
    }

    // Sunshine signs with PKCS#1 v1.5. Both digests are accepted because the
    // older hosts that hash the handshake with SHA-1 sign with it too.
    let key_sha256 = signature::UnparsedPublicKey::new(
        &signature::RSA_PKCS1_2048_8192_SHA256,
        &server_cert.public_key,
    );
    if key_sha256.verify(signed, signature).is_ok() {
        return Ok(());
    }
    let key_sha1 = signature::UnparsedPublicKey::new(
        &signature::RSA_PKCS1_2048_8192_SHA1_FOR_LEGACY_USE_ONLY,
        &server_cert.public_key,
    );
    key_sha1.verify(signed, signature).map_err(|_| {
        CertError::SigningFailed(
            "the host's signature over its pairing secret did not check out".into(),
        )
    })
}

/// Sign the pairing secret with this client's own key.
///
/// The host checks this against the certificate it was handed, which is what
/// proves this client holds the key for it.
///
/// # On key types
///
/// moonlight-qt always uses RSA-2048, so that is the only kind Sunshine has
/// ever been given. A `ClientIdentity` minted by [`ClientIdentity::generate`]
/// is EC P-256, and whether Sunshine accepts an ECDSA signature here depends
/// on its verification being algorithm-agnostic. Both are attempted, with
/// the kind named in any error, so a refusal says which it was.
///
/// [`ClientIdentity::generate`]: crate::identity::ClientIdentity::generate
pub fn sign_with_identity(identity: &ClientIdentity, message: &[u8]) -> Result<Vec<u8>, CertError> {
    use ring::rand::SystemRandom;
    use ring::signature;

    let key_der = private_key_der(identity)?;
    let rng = SystemRandom::new();

    // RSA first: it is what a borrowed moonlight-qt identity will be.
    if let Ok(pair) = signature::RsaKeyPair::from_pkcs8(&key_der) {
        let mut out = vec![0u8; pair.public().modulus_len()];
        pair.sign(&signature::RSA_PKCS1_SHA256, &rng, message, &mut out)
            .map_err(|e| CertError::SigningFailed(e.to_string()))?;
        return Ok(out);
    }

    // Then EC P-256, which is what a freshly minted identity is. ASN.1 DER
    // rather than fixed-width, because that is what OpenSSL — and so
    // Sunshine — expects to verify.
    if let Ok(pair) = signature::EcdsaKeyPair::from_pkcs8(
        &signature::ECDSA_P256_SHA256_ASN1_SIGNING,
        &key_der,
        &rng,
    ) {
        return pair
            .sign(&rng, message)
            .map(|sig| sig.as_ref().to_vec())
            .map_err(|e| CertError::SigningFailed(e.to_string()));
    }

    Err(CertError::UnsupportedKey(
        "this client's private key is neither RSA nor EC P-256, so it cannot sign a pairing".into(),
    ))
}

/// The PKCS#8 DER behind an identity's PEM private key.
fn private_key_der(identity: &ClientIdentity) -> Result<Vec<u8>, CertError> {
    let mut reader = identity.key_pem.as_slice();
    rustls_pemfile::private_key(&mut reader)
        .ok()
        .flatten()
        .map(|key| key.secret_der().to_vec())
        .ok_or_else(|| CertError::Unparseable("the private key is not readable PEM".into()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn minted() -> ClientIdentity {
        ClientIdentity::generate("dusk-pairing-test").expect("a minted identity")
    }

    #[test]
    fn a_minted_certificate_parses_and_has_a_signature() {
        let id = minted();
        let parsed = parse_pem(&id.cert_pem).expect("parses");
        assert!(!parsed.signature.is_empty(), "no signature bytes");
        assert!(!parsed.public_key.is_empty(), "no public key");
        // rcgen's default is EC P-256, so this is the case the handshake has
        // to cope with on a freshly minted identity.
        assert!(!parsed.is_rsa, "rcgen's default is EC, not RSA");
    }

    #[test]
    fn nonsense_is_not_a_certificate() {
        assert!(matches!(
            parse_pem(b"not a certificate"),
            Err(CertError::Unparseable(_))
        ));
    }

    #[test]
    fn a_client_can_sign_with_a_minted_identity() {
        let id = minted();
        let signature = sign_with_identity(&id, b"the pairing secret").expect("signs");
        assert!(!signature.is_empty());
        // Signing twice over the same message gives different bytes: ECDSA
        // is randomised. Worth asserting so nobody treats it as a digest.
        let again = sign_with_identity(&id, b"the pairing secret").expect("signs");
        assert_ne!(signature, again);
    }

    /// The signature must actually verify against the certificate's own
    /// public key, which is what the host will check it with.
    #[test]
    fn what_was_signed_verifies_against_the_certificate() {
        use ring::signature;
        let id = minted();
        let parsed = parse_pem(&id.cert_pem).unwrap();
        let message = b"the pairing secret";
        let sig = sign_with_identity(&id, message).unwrap();

        // An EC public key's SPKI bits are the uncompressed point, which is
        // exactly what ring's ECDSA verifier takes.
        let key = signature::UnparsedPublicKey::new(
            &signature::ECDSA_P256_SHA256_ASN1,
            &parsed.public_key,
        );
        assert!(
            key.verify(message, &sig).is_ok(),
            "the host could not verify this"
        );
    }

    #[test]
    fn an_unreadable_key_is_refused_rather_than_guessed_at() {
        let broken = ClientIdentity {
            cert_pem: b"-----BEGIN CERTIFICATE-----\nx\n-----END CERTIFICATE-----\n".to_vec(),
            key_pem: b"-----BEGIN PRIVATE KEY-----\nnot-base64!!\n-----END PRIVATE KEY-----\n"
                .to_vec(),
        };
        assert!(sign_with_identity(&broken, b"x").is_err());
    }

    #[test]
    fn a_non_rsa_host_certificate_is_named_rather_than_mishandled() {
        let id = minted();
        let parsed = parse_pem(&id.cert_pem).unwrap();
        // A minted identity is EC, which stands in for a host whose
        // certificate is not the RSA one Sunshine actually uses.
        assert!(matches!(
            verify_server_signature(&parsed, b"secret", b"signature"),
            Err(CertError::UnsupportedKey(_))
        ));
    }
}
