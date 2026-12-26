//! Sunshine's state file (`sunshine_state.json`): where it keeps the list of
//! clients it has paired. Dusk writes a client's certificate straight into it
//! so your own machines pair without a PIN.
//!
//! This module is pure file handling. It only ever adds or removes
//! `named_devices` entries whose `uuid` Dusk was told about; every other
//! entry and every field it does not understand is left as it was found.

use std::path::{Path, PathBuf};

use serde_json::{json, Map, Value};

/// A client Sunshine should trust.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NamedDevice {
    pub name: String,
    pub cert: String,
    pub uuid: String,
}

#[derive(Debug, thiserror::Error)]
pub enum StateFileError {
    #[error("Sunshine's state file does not exist")]
    Missing,
    #[error("could not read Sunshine's state file: {0}")]
    Unreadable(String),
    #[error("could not write Sunshine's state file: {0}")]
    Unwritable(String),
    #[error("Sunshine's state file has a shape Dusk does not recognise")]
    UnknownShape,
}

/// Sunshine's configuration directory.
pub fn config_dir() -> Option<PathBuf> {
    #[cfg(windows)]
    {
        let base = std::env::var_os("ProgramFiles")?;
        Some(PathBuf::from(base).join("Sunshine").join("config"))
    }
    #[cfg(not(windows))]
    {
        let xdg = std::env::var_os("XDG_CONFIG_HOME").filter(|v| !v.is_empty());
        let base = match xdg {
            Some(x) => PathBuf::from(x),
            None => {
                PathBuf::from(std::env::var_os("HOME").filter(|v| !v.is_empty())?).join(".config")
            }
        };
        Some(base.join("sunshine"))
    }
}

/// A path named in Sunshine's config: absolute as given, relative to the
/// config directory otherwise. An unset key (or no config at all) means the
/// default.
fn configured_path(
    config: Option<&Map<String, Value>>,
    key: &str,
    default: &str,
) -> Option<PathBuf> {
    let dir = config_dir()?;
    let set = config
        .and_then(|c| c.get(key))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty());
    Some(dir.join(set.unwrap_or(default)))
}

pub fn state_path(config: Option<&Map<String, Value>>) -> Option<PathBuf> {
    configured_path(config, "file_state", "sunshine_state.json")
}

pub fn server_cert_path(config: Option<&Map<String, Value>>) -> Option<PathBuf> {
    configured_path(config, "cert", "credentials/cacert.pem")
}

pub fn server_key_path(config: Option<&Map<String, Value>>) -> Option<PathBuf> {
    configured_path(config, "pkey", "credentials/cakey.pem")
}

// Pairing by certificate hashes the same PEM text on both ends, and a client
// has no state file to read, so this moved to `dusk_core::pem`. Re-exported
// at its old path: comparing Sunshine's stored certificates is still what it
// is for here.
pub use dusk_core::pem::normalise_pem;

fn devices(state: &Value) -> Result<Option<&Vec<Value>>, StateFileError> {
    let root = state
        .get("root")
        .and_then(Value::as_object)
        .ok_or(StateFileError::UnknownShape)?;
    match root.get("named_devices") {
        None => Ok(None),
        Some(Value::Array(list)) => Ok(Some(list)),
        Some(_) => Err(StateFileError::UnknownShape),
    }
}

fn str_field<'a>(entry: &'a Value, key: &str) -> Option<&'a str> {
    entry.get(key).and_then(Value::as_str)
}

/// The certificate of every client Sunshine has paired, as it keeps them.
/// A state file of an unrecognised shape has none.
pub fn paired_certs(state: &Value) -> Vec<String> {
    devices(state)
        .ok()
        .flatten()
        .map(|list| {
            list.iter()
                .filter_map(|e| str_field(e, "cert"))
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

/// The entries to take out so that each certificate is listed once.
///
/// Pairing with a PIN always adds an entry, even for a client already
/// listed, and a host with one certificate listed twice answers that client
/// "not authorised" — so pairing again to fix a problem locks the device
/// out. An entry whose uuid is in `ours` is the one kept, so that taking the
/// machine off the account still finds it; otherwise the newest. A disabled
/// entry is kept only when there is no other.
pub fn repeats(state: &Value, ours: &[String]) -> Vec<String> {
    let Ok(Some(list)) = devices(state) else {
        return Vec::new();
    };
    let mut by_cert: Vec<(String, Vec<&Value>)> = Vec::new();
    for entry in list {
        let Some(cert) = str_field(entry, "cert").map(normalise_pem) else {
            continue;
        };
        if cert.is_empty() {
            continue;
        }
        match by_cert.iter_mut().find(|(c, _)| *c == cert) {
            Some((_, entries)) => entries.push(entry),
            None => by_cert.push((cert, vec![entry])),
        }
    }
    let mut out = Vec::new();
    for (_, entries) in by_cert.iter().filter(|(_, e)| e.len() > 1) {
        let uuid = |e: &Value| str_field(e, "uuid").map(str::to_string);
        // The last of equals wins, which is the newest.
        let Some(keep) = entries
            .iter()
            .filter_map(|e| uuid(e).map(|u| (enabled(e), ours.contains(&u), u)))
            .enumerate()
            .max_by_key(|(at, (enabled, ours, _))| (*enabled, *ours, *at))
            .map(|(_, (_, _, u))| u)
        else {
            continue;
        };
        out.extend(
            entries
                .iter()
                .filter_map(|e| uuid(e))
                .filter(|u| *u != keep),
        );
    }
    out
}

/// Sunshine writes this as text or as a boolean, and an entry without it is
/// an enabled one.
fn enabled(entry: &Value) -> bool {
    match entry.get("enabled") {
        Some(Value::Bool(on)) => *on,
        Some(Value::String(on)) => on != "false",
        _ => true,
    }
}

/// Apply Dusk's additions and removals to a parsed state file. `Ok(None)`
/// means nothing would change, so there is nothing to write.
pub fn merge(
    state: &Value,
    add: &[NamedDevice],
    remove_uuids: &[String],
) -> Result<Option<Value>, StateFileError> {
    let existing = devices(state)?;
    let mut list: Vec<Value> = existing.cloned().unwrap_or_default();
    let mut changed = false;

    let before = list.len();
    list.retain(|e| !str_field(e, "uuid").is_some_and(|u| remove_uuids.iter().any(|r| r == u)));
    changed |= list.len() != before;

    for device in add {
        let cert = normalise_pem(&device.cert);
        let present = list.iter().any(|e| {
            str_field(e, "uuid") == Some(device.uuid.as_str())
                || str_field(e, "cert").is_some_and(|c| normalise_pem(c) == cert)
        });
        if !present {
            list.push(json!({
                "name": device.name,
                "cert": device.cert,
                "uuid": device.uuid,
                "enabled": "true",
            }));
            changed = true;
        }
    }

    if !changed {
        return Ok(None);
    }
    let mut merged = state.clone();
    merged["root"]["named_devices"] = Value::Array(list);
    Ok(Some(merged))
}

pub fn read(path: &Path) -> Result<Value, StateFileError> {
    let text = std::fs::read_to_string(path).map_err(|e| match e.kind() {
        std::io::ErrorKind::NotFound => StateFileError::Missing,
        _ => StateFileError::Unreadable(e.to_string()),
    })?;
    serde_json::from_str(&text).map_err(|e| StateFileError::Unreadable(e.to_string()))
}

/// Write the whole file to a sibling temp file, flush it, then rename it into
/// place, so Sunshine never reads half a file and a crash never leaves one.
pub fn write_atomic(path: &Path, state: &Value) -> Result<(), StateFileError> {
    let text = serde_json::to_string_pretty(state)
        .map_err(|e| StateFileError::Unwritable(e.to_string()))?;
    crate::store::write_atomically(path, text.as_bytes())
        .map_err(|e| StateFileError::Unwritable(e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn listing(entries: &[(&str, &str, &str)]) -> Value {
        let list: Vec<Value> = entries
            .iter()
            .map(|(uuid, cert, on)| json!({"name": "x", "cert": cert, "uuid": uuid, "enabled": on}))
            .collect();
        json!({"root": {"uniqueid": "H", "named_devices": list}})
    }

    #[test]
    fn a_certificate_listed_five_times_keeps_the_newest() {
        let state = listing(&[
            ("A", "PHONE", "true"),
            ("B", "PHONE", "true"),
            ("X", "OTHER", "true"),
            ("C", "PHONE", "true"),
        ]);
        assert_eq!(repeats(&state, &[]), ["A", "B"]);
    }

    #[test]
    fn the_entry_dusk_made_is_the_one_kept() {
        let state = listing(&[("A", "PHONE", "true"), ("B", "PHONE", "true")]);
        assert_eq!(repeats(&state, &["A".to_string()]), ["B"]);
    }

    #[test]
    fn a_disabled_entry_is_never_kept_over_a_working_one() {
        let state = listing(&[("A", "PHONE", "true"), ("B", "PHONE", "false")]);
        assert_eq!(repeats(&state, &["B".to_string()]), ["B"]);
    }

    #[test]
    fn a_list_with_no_repeats_is_left_alone() {
        let state = listing(&[("A", "PHONE", "true"), ("B", "OTHER", "true")]);
        assert!(repeats(&state, &[]).is_empty());
        assert!(repeats(&json!({"root": {}}), &[]).is_empty());
        assert!(repeats(&json!({}), &[]).is_empty());
        // Entries with no certificate are not copies of each other.
        let blank = listing(&[("A", "", "true"), ("B", "", "true")]);
        assert!(repeats(&blank, &[]).is_empty());
    }

    const FIXTURE: &str = r#"{
  "username": "sunny",
  "salt": "abc",
  "password": "hash",
  "root": {
    "future": 1,
    "uniqueid": "HOST-ID",
    "named_devices": [
      {"name": "Phone", "cert": "-----BEGIN CERTIFICATE-----\nFOREIGN\n-----END CERTIFICATE-----\n", "uuid": "U1", "enabled": "true"}
    ]
  }
}"#;

    fn state() -> Value {
        serde_json::from_str(FIXTURE).unwrap()
    }

    fn dev(uuid: &str, body: &str) -> NamedDevice {
        NamedDevice {
            name: format!("dev-{uuid}"),
            cert: format!("-----BEGIN CERTIFICATE-----\n{body}\n-----END CERTIFICATE-----\n"),
            uuid: uuid.to_string(),
        }
    }

    fn named(v: &Value) -> &Vec<Value> {
        v["root"]["named_devices"].as_array().unwrap()
    }

    #[test]
    fn a_device_is_added_with_enabled_as_the_string_true() {
        let d = dev("D1", "MINE");
        let out = merge(&state(), std::slice::from_ref(&d), &[])
            .unwrap()
            .unwrap();
        assert_eq!(
            named(&out).last().unwrap(),
            &json!({"name": d.name, "cert": d.cert, "uuid": d.uuid, "enabled": "true"})
        );
    }

    #[test]
    fn everything_dusk_does_not_own_is_kept() {
        let before = state();
        let out = merge(&before, &[dev("D1", "MINE")], &[]).unwrap().unwrap();
        for key in ["username", "salt", "password"] {
            assert_eq!(out[key], before[key]);
        }
        assert_eq!(out["root"]["uniqueid"], before["root"]["uniqueid"]);
        assert_eq!(out["root"]["future"], json!(1));
        assert_eq!(named(&out)[0], named(&before)[0]);
    }

    #[test]
    fn adding_what_is_already_there_changes_nothing() {
        let d = dev("D1", "MINE");
        let with = merge(&state(), std::slice::from_ref(&d), &[])
            .unwrap()
            .unwrap();
        assert!(merge(&with, &[d], &[]).unwrap().is_none());
    }

    #[test]
    fn a_certificate_already_paired_is_not_added_twice() {
        let s = state();
        let cert = "-----BEGIN CERTIFICATE-----\r\nFOREIGN\r\n-----END CERTIFICATE-----\r\n";
        let d = NamedDevice {
            name: "x".into(),
            cert: cert.into(),
            uuid: "U2".into(),
        };
        assert!(merge(&s, std::slice::from_ref(&d), &[]).unwrap().is_none());
        assert!(merge(&s, &[], &["U2".to_string()]).unwrap().is_none());
    }

    #[test]
    fn only_listed_uuids_are_removed() {
        let d = dev("D1", "MINE");
        let with = merge(&state(), std::slice::from_ref(&d), &[])
            .unwrap()
            .unwrap();
        let out = merge(&with, &[], &[d.uuid]).unwrap().unwrap();
        assert_eq!(named(&out).len(), 1);
        assert_eq!(named(&out)[0]["uuid"], "U1");
    }

    #[test]
    fn a_state_with_no_devices_yet_gets_the_list() {
        let mut s = state();
        s["root"].as_object_mut().unwrap().remove("named_devices");
        let d = dev("D1", "MINE");
        let out = merge(&s, std::slice::from_ref(&d), &[]).unwrap().unwrap();
        assert_eq!(named(&out).len(), 1);
        assert_eq!(named(&out)[0]["uuid"], "D1");
    }

    #[test]
    fn an_unrecognised_shape_is_refused_not_rewritten() {
        let mut s = state();
        s["root"]["named_devices"] = json!({});
        assert!(matches!(
            merge(&s, &[dev("D1", "M")], &[]),
            Err(StateFileError::UnknownShape)
        ));
        let no_root = json!({"username": "x"});
        assert!(matches!(
            merge(&no_root, &[dev("D1", "M")], &[]),
            Err(StateFileError::UnknownShape)
        ));
    }

    #[test]
    fn file_state_moves_the_file_relative_to_the_config_dir() {
        let Some(dir) = config_dir() else { return };
        let cfg = json!({"file_state": "other.json"});
        let p = state_path(cfg.as_object()).unwrap();
        assert_eq!(p, dir.join("other.json"));
        assert!(p.ends_with("sunshine/other.json") || p.ends_with("Sunshine/config/other.json"));

        let abs = std::env::temp_dir().join("abs-state.json");
        let cfg = json!({"file_state": abs.to_str().unwrap()});
        assert_eq!(state_path(cfg.as_object()).unwrap(), abs);

        assert_eq!(state_path(None).unwrap(), dir.join("sunshine_state.json"));
        assert_eq!(
            server_cert_path(None).unwrap(),
            dir.join("credentials/cacert.pem")
        );
    }

    #[test]
    fn a_write_lands_whole_and_reads_back() {
        let dir = std::env::temp_dir().join(format!("dusk-state-file-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("sunshine_state.json");
        write_atomic(&path, &state()).unwrap();
        assert_eq!(read(&path).unwrap(), state());
        let left: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().collect();
        assert_eq!(left.len(), 1, "no temp file left behind");
        assert!(matches!(
            read(&dir.join("nope.json")),
            Err(StateFileError::Missing)
        ));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_rewrite_keeps_sunshines_key_order() {
        let text = r#"{
  "username": "u",
  "salt": "s",
  "password": "p",
  "root": {
    "uniqueid": "ID",
    "named_devices": [
      {"name": "Phone", "cert": "C", "uuid": "U1", "enabled": "true"}
    ]
  }
}"#;
        let before: Value = serde_json::from_str(text).unwrap();
        let out = merge(&before, &[dev("D1", "MINE")], &[]).unwrap().unwrap();
        let written = serde_json::to_string_pretty(&out).unwrap();
        let keys = |v: &Value| -> Vec<String> { v.as_object().unwrap().keys().cloned().collect() };
        assert_eq!(keys(&out), ["username", "salt", "password", "root"]);
        assert_eq!(keys(&out["root"]), ["uniqueid", "named_devices"]);
        for entry in named(&out) {
            assert_eq!(keys(entry), ["name", "cert", "uuid", "enabled"]);
        }
        // Same order in the text that lands on disk, not just in memory.
        let at = |needle: &str| written.find(needle).unwrap();
        assert!(at("\"username\"") < at("\"salt\""));
        assert!(at("\"salt\"") < at("\"password\""));
        assert!(at("\"password\"") < at("\"root\""));
        assert!(at("\"uniqueid\"") < at("\"named_devices\""));
    }

    #[cfg(unix)]
    #[test]
    fn a_rewrite_keeps_the_files_mode() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("dusk-state-mode-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("sunshine_state.json");
        std::fs::write(&path, "{}").unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        write_atomic(&path, &state()).unwrap();
        let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn paired_certs_come_from_the_state_file() {
        let certs = paired_certs(&state());
        assert_eq!(
            certs,
            ["-----BEGIN CERTIFICATE-----\nFOREIGN\n-----END CERTIFICATE-----\n"]
        );
        assert!(paired_certs(&json!({"username": "x"})).is_empty());
    }

    #[test]
    fn pem_normalising_ignores_line_endings_and_trailing_space() {
        assert_eq!(normalise_pem("A \r\nB\r\n\r\n"), "A\nB");
    }
}
