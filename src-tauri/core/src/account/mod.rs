//! Signing in, so your own machines trust each other without being asked.
//!
//! The keys, the sealed payloads, the GitHub calls that carry them — and
//! [`session`], which is the sign-in itself: reading it, keeping it, checking
//! another machine's pairing proof against the account's list.
//!
//! All of it is portable, because both halves of Dusk need all of it: a phone
//! takes part in the same scheme as a desktop and must follow the same rules
//! about identities it must not replace and tokens that have lapsed. What
//! stays in the app crate is only what needs a window or a desktop's
//! keystore.

pub mod github;
pub mod keys;
pub mod sealed;
pub mod session;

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
