//! Bake the GitHub OAuth client ID into this crate.
//!
//! `account::github::client_id` reads it with `option_env!`, which is
//! resolved when *this* crate is compiled — so the value has to be in the
//! environment here, and cargo has to be told to rebuild when it changes.
//! Without the `rerun-if-env-changed` below, a build that set the ID after
//! one that did not would reuse the compiled crate and ship an app that says
//! sign-in is unavailable.
//!
//! The app crate's `build.rs` does the same for itself. This one exists
//! because the phone does not build the app crate at all: it links
//! `dusk-ffi` over this crate, and nothing else in that chain would pass the
//! ID down.
//!
//! The ID is public by design — the device flow has no secret — so baking it
//! in is safe. CI sets it from a repository variable; a local build can keep
//! it in the repo's untracked `.env`.

fn main() {
    const KEY: &str = "DUSK_GITHUB_CLIENT_ID";
    println!("cargo:rerun-if-env-changed={KEY}");
    println!("cargo:rerun-if-changed=../../.env");
    if std::env::var(KEY).is_ok_and(|v| !v.trim().is_empty()) {
        return;
    }
    let Ok(dotenv) = std::fs::read_to_string("../../.env") else {
        return;
    };
    let value = dotenv.lines().find_map(|line| {
        let line = line.trim().strip_prefix("export ").unwrap_or(line.trim());
        let (key, value) = line.split_once('=')?;
        (key.trim() == KEY).then(|| value.trim().trim_matches(['"', '\'']).to_string())
    });
    if let Some(value) = value.filter(|v| !v.is_empty()) {
        println!("cargo:rustc-env={KEY}={value}");
    }
}
