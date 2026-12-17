//! The HTTP clients Dusk talks to a host with.
//!
//! Lifted out of `state` unchanged. Nothing here was ever Tauri-aware — it
//! sat next to `AppState` because that is who built the clients — and every
//! reason the TLS config is assembled by hand is a property of Sunshine, not
//! of the platform Dusk is running on. A client on any OS needs exactly this.

use std::sync::Arc;
use std::time::Duration;

use crate::identity::ClientIdentity;

/// # Why pooling is off
///
/// Sunshine closes the connection after each response:
///
/// ```text
/// * Connection #0 to host 192.168.50.146 left intact
/// * Connection 0 seems to be dead
/// ```
///
/// curl notices and silently reconnects. hyper's pool keeps the dead socket
/// and whether the next request notices in time is a race, so a poll every
/// five seconds fails intermittently with nothing but "error sending
/// request" — which reads like an unreachable host and is not. Pooling buys
/// nothing against a server that closes every connection, so it is off.
fn client_builder() -> reqwest::ClientBuilder {
    reqwest::Client::builder()
        .connect_timeout(Duration::from_millis(1500))
        .pool_max_idle_per_host(0)
}

/// An unauthenticated client for the plain GameStream port.
pub fn plain_client() -> reqwest::Result<reqwest::Client> {
    client_builder().build()
}

/// Accept whatever certificate Sunshine presents.
///
/// Not laziness: Sunshine serves a self-signed certificate, so ordinary
/// verification can only ever fail. Moonlight's own answer is to pin the
/// certificate it was handed at pairing, and Dusk should do the same once it
/// drives pairing — until then this endpoint is read-only and carries
/// nothing secret, but it is a real gap and it closes with the pairing work.
#[derive(Debug)]
struct AcceptAnyServerCert(Arc<rustls::crypto::CryptoProvider>);

impl rustls::client::danger::ServerCertVerifier for AcceptAnyServerCert {
    fn verify_server_cert(
        &self,
        _end_entity: &rustls::pki_types::CertificateDer<'_>,
        _intermediates: &[rustls::pki_types::CertificateDer<'_>],
        _server_name: &rustls::pki_types::ServerName<'_>,
        _ocsp_response: &[u8],
        _now: rustls::pki_types::UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        Ok(rustls::client::danger::ServerCertVerified::assertion())
    }

    // The signature checks stay real. Only the certificate's provenance is
    // waived; a handshake that does not actually hold the key still fails.
    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.0.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.0.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        self.0.signature_verification_algorithms.supported_schemes()
    }
}

/// Build a client that presents the Moonlight identity.
///
/// # Why the TLS config is built by hand
///
/// Sunshine aborts a *resumed* handshake. Measured against a real host, one
/// reqwest client reusing its rustls session cache goes: first request fine,
/// the next two killed with `received fatal alert: InternalError`, then one
/// fine again as rustls gives up on the ticket and does a full handshake.
/// Eight requests through eight fresh clients succeed eight times. So the
/// server is healthy and the session cache is the whole problem.
///
/// Capping to TLS 1.2 makes it worse rather than better, so this is not a
/// 1.3-ticket quirk. reqwest exposes no resumption knob, which is why the
/// `rustls::ClientConfig` is assembled here instead of through the builder.
pub fn tls_client(identity: &ClientIdentity) -> Option<reqwest::Client> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());

    let certs = rustls_pemfile::certs(&mut identity.cert_pem.as_slice())
        .collect::<Result<Vec<_>, _>>()
        .ok()?;
    let key = rustls_pemfile::private_key(&mut identity.key_pem.as_slice())
        .ok()
        .flatten()?;

    let mut config = rustls::ClientConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .ok()?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(AcceptAnyServerCert(provider)))
        .with_client_auth_cert(certs, key)
        .map_err(|err| {
            eprintln!("dusk: moonlight identity unusable, falling back to plain probes: {err}")
        })
        .ok()?;

    config.resumption = rustls::client::Resumption::disabled();

    // `tls_info` keeps the certificate the host presented on each response,
    // which is how the poller notices a host that minted a new one. reqwest
    // honours it for a preconfigured rustls config as for its own.
    client_builder()
        .use_preconfigured_tls(config)
        .tls_info(true)
        .build()
        .map_err(|err| eprintln!("dusk: could not build TLS client: {err}"))
        .ok()
}

/// A client for the pairing port with an identity made up on the spot.
///
/// What the host's watchdog asks its own pairing port with. Only whether
/// the port answers matters, but Sunshine requires *a* client certificate
/// to complete the handshake at all: offered none, a healthy host fails the
/// handshake, which from outside looks the same as a dead one. Offered one
/// it has never seen, it answers "not authorized" over HTTP, which is an
/// answer. So the watchdog mints one. Nothing is ever paired with it, and
/// it goes when Dusk does.
pub fn loopback_tls_client() -> Option<reqwest::Client> {
    let minted = rcgen::generate_simple_self_signed(vec!["dusk-watchdog".to_string()])
        .map_err(|err| eprintln!("dusk: could not mint the watchdog's certificate: {err}"))
        .ok()?;
    let identity = ClientIdentity {
        cert_pem: minted.cert.pem().into_bytes(),
        key_pem: minted.key_pair.serialize_pem().into_bytes(),
    };
    tls_client(&identity)
}
