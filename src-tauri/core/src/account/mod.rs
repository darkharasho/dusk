//! The account's portable parts: its keys, its sealed payloads, and the
//! GitHub calls that carry them.
//!
//! The orchestration — the poll loop, the snapshot it emits, the state it
//! shares with the rest of the app — stays in the app crate's `account`,
//! which re-exports these three. Nothing here knows what a window is.

pub mod github;
pub mod keys;
pub mod sealed;
