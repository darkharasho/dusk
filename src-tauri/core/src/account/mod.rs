//! The account's portable parts: its keys, its sealed payloads, and the
//! GitHub calls that carry them.
//!
//! The orchestration — the poll loop, the snapshot it emits, the state it
//! shares with the rest of the app — stays in the app crate's `account`,
//! which re-exports these three. Nothing here knows what a window is.

pub mod github;
pub mod keys;
pub mod sealed;

use serde::{Deserialize, Serialize};

/// What a signed pairing request carries.
///
/// The wire shape both halves of a certificate pairing exchange, so it sits
/// beside the keys that sign it rather than with the sign-in state that
/// happens to hold one.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Proof {
    pub account: u64,
    pub machine: String,
    pub signature: String,
}
