//! Signing in, as the desktop app does it.
//!
//! The scheme itself — the keys, the sealed payloads, the GitHub calls, and
//! the sign-in state that checks another machine's pairing proof against the
//! account's machine list — is in [`dusk_core::account`], because the phone
//! takes part in exactly the same scheme and every rule in it has to hold on
//! both. Re-exported at their old paths so call sites read unchanged.
//!
//! What is left here is what only a desktop has: the keystore it keeps the
//! sign-in in, and a window to emit an event at when a sign-in finishes.

pub use dusk_core::account::session::{
    AccountMachine, AccountView, Membership, SignInCode, Stored, Vouch, LIST_MAX_AGE,
};
pub use dusk_core::account::{github, keys, Proof};

use std::sync::Arc;

use dusk_core::account::session::AccountSession;
use serde::Serialize;
use tauri::{AppHandle, Emitter};

use crate::state::AppState;

pub const ACCOUNT_EVENT: &str = "dusk://account";

/// The desktop's sign-in state: core's, over this machine's keystore.
pub type AccountState = AccountSession;

/// A sign-in state backed by [`crate::secrets`].
///
/// A function rather than a `Default` impl: core deliberately has none, since
/// a session over a keystore that silently forgets looks exactly like one
/// that works until the next launch.
pub fn keystore_session() -> AccountState {
    AccountSession::new(
        Arc::new(read_keystore),
        Arc::new(|stored| match stored {
            Some(s) => write_keystore(s),
            None => clear_keystore(),
        }),
    )
}

/// How a sign-in waited on in the background ended.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountEvent {
    pub error: Option<String>,
}

/// Start signing in. Returns the code to show; the rest happens in the
/// background and ends with an [`ACCOUNT_EVENT`].
pub async fn begin(app: AppHandle, state: Arc<AppState>) -> Result<SignInCode, String> {
    let client_id =
        github::client_id().ok_or("This build of Dusk was made without GitHub sign-in.")?;
    let code = github::start(&state.http, &client_id).await?;
    let shown = SignInCode {
        user_code: code.user_code.clone(),
        verification_url: github::VERIFICATION_URL.into(),
        expires_in: code.expires_in,
    };

    let worker = state.clone();
    let task = tauri::async_runtime::spawn(async move {
        let result = wait_for_token(&worker.http, &client_id, &code).await;
        let result = match result {
            Ok(token) => finish(&worker.http, &worker.account, token)
                .await
                .map(|_| ()),
            Err(err) => Err(err),
        };
        let _ = app.emit(
            ACCOUNT_EVENT,
            AccountEvent {
                error: result.err(),
            },
        );
    });
    state.account.waiting_on(task.inner().abort_handle()).await;
    Ok(shown)
}

pub async fn cancel(state: &AppState) {
    state.account.stop_waiting().await;
}

pub use dusk_core::account::session::wait_for_token;

/// Record the sign-in and publish this machine's public key to the account.
///
/// This machine hosts, so its entry is not a client-only one: it is a machine
/// your others may be offered a stream from.
pub(crate) async fn finish(
    http: &reqwest::Client,
    account: &AccountState,
    tokens: github::Tokens,
) -> Result<github::User, String> {
    dusk_core::account::session::finish(
        http,
        account,
        tokens,
        &crate::peer::host_name(),
        false,
    )
    .await
}

/// Tell the account where this machine answers, if that has changed.
pub async fn publish_addresses(account: &AccountState, http: &reqwest::Client) {
    account
        .publish_addresses(
            http,
            &crate::peer::host_name(),
            crate::reachable_addresses(),
            false,
        )
        .await;
}

/// Forget the sign-in here, and take this machine off the account's list
/// so the others stop trusting it.
pub async fn sign_out(state: &AppState) -> Result<(), String> {
    dusk_core::account::session::sign_out(&state.http, &state.account).await;
    // After the sign-in is cleared, never before: the reconciler asks for
    // the membership, which only reads as signed out once the stored
    // account is gone. Nudged earlier, it could still see the old list and
    // keep every pairing until the next tick.
    state.reconciler.nudge();
    Ok(())
}

fn read_keystore() -> Result<Option<Stored>, String> {
    match crate::secrets::get(crate::secrets::ACCOUNT)? {
        Some(raw) => serde_json::from_str(&raw)
            .map(Some)
            .map_err(|e| e.to_string()),
        None => Ok(None),
    }
}

fn write_keystore(stored: &Stored) -> Result<(), String> {
    let raw = serde_json::to_string(stored).map_err(|e| e.to_string())?;
    crate::secrets::set(crate::secrets::ACCOUNT, &raw)
}

fn clear_keystore() -> Result<(), String> {
    crate::secrets::delete(crate::secrets::ACCOUNT)
}
