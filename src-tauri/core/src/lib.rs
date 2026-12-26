//! The half of Dusk that does not care what it is running on.
//!
//! Dusk's app crate is a desktop host: it registers services, installs a
//! virtual display driver, owns a tray icon and drives a stream client as a
//! child process. None of that exists on a phone, and a phone cannot host
//! anyway — it can only ever connect.
//!
//! What a connecting client *does* need is all here: the host records and
//! the snapshot shape (`model`, `store`), the GameStream queries that decide
//! whether a host is up and whether it knows us (`serverinfo`, `applist`),
//! the identity a pairing is bound to (`identity`), the clients that carry
//! those queries (`tls`), and the account machinery that lets your own
//! machines vouch for each other so pairing needs no PIN (`account`).
//!
//! The rule for this crate: no Tauri, no subprocesses, no assumption that
//! this machine can be a host. Everything in it compiles for
//! `aarch64-apple-ios` as readily as for the desktop.

pub mod account;
pub mod applist;
pub mod cert_pairing;
pub mod hex;
pub mod identity;
pub mod launch;
pub mod model;
pub mod pairing;
pub mod peer;
pub mod pem;
pub mod prefs;
pub mod serverinfo;
pub mod store;
pub mod tls;

pub use identity::ClientIdentity;

/// The HTTP client every call here takes, re-exported so a crate built on
/// this one does not have to name the same version and the same TLS features
/// a second time and hope they match.
pub use reqwest;
