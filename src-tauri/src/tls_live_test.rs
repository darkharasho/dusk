//! Against a real host, set `DUSK_TEST_HOST` to its address.
//!
//! This is the regression guard for TLS session resumption: Sunshine aborts
//! a resumed handshake, and the failure only shows on the *second* request
//! through a client that has cached a session — so a single-request test
//! would pass while the app failed every few seconds. Ignored by default
//! because it needs a paired host on the network.
//!
//! It sits in the app crate rather than beside `applist` in `dusk-core`
//! because it reads moonlight-qt's identity store to get a certificate the
//! host already knows, and that store is desktop-only.

#[tokio::test]
#[ignore]
async fn repeated_requests_through_one_client_all_succeed() {
    let Ok(addr) = std::env::var("DUSK_TEST_HOST") else {
        eprintln!("skipping: set DUSK_TEST_HOST to a paired host's address");
        return;
    };
    // No resource directory: a test is not running out of a bundle, so
    // the client it finds is a developer's checkout or a system install.
    let client_bin = crate::moonlight::Moonlight::discover(None);
    let id = crate::moonlight::identity::load(client_bin.as_ref()).expect("a moonlight identity");
    let client = crate::state::tls_client(&id).expect("a TLS client");

    for attempt in 1..=8 {
        let apps = crate::applist::query(&client, &addr, 47984)
            .await
            .unwrap_or_else(|e| panic!("attempt {attempt} failed: {e}"));
        assert!(!apps.is_empty(), "attempt {attempt} returned no apps");
    }
}
