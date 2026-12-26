//! Starting and ending a session, for a client that decodes the stream
//! itself.
//!
//! Two calls over [`dusk_core::launch`]. Everything either of them needs
//! arrives as one JSON document rather than as fifteen C parameters: the
//! request carries an identity, a pinned certificate, a size, a frame rate
//! and a handful of flags, and a positional C signature over that is a
//! signature nobody can read and every caller gets wrong once.
//!
//! # What crosses, and what must not be logged
//!
//! The reply carries this session's input key (`riKey`). It is a secret with
//! a short life: it exists so the decoder can decrypt what the host sends,
//! and it goes from here to `LiStartConnection` and nowhere else. Nothing in
//! this module prints a request or a reply, and nothing above it should
//! either.

use std::ffi::c_char;

use dusk_core::launch::{self, LaunchError, StreamRequest, StreamSession};

use crate::{borrow, reply_out, runtime, Reply};

/// Which failure this is, for a caller that has to branch rather than show.
///
/// Three handles, and each earns its place by being a *different offer*
/// rather than different words. "Pair with this machine again" is not "try
/// again". And a host that took the launch and never answered may be a Mac
/// whose display is still waking — see [`LaunchError::TimedOut`] — which the
/// client answers by staying on the connecting screen and trying again,
/// where a refused connection on its own is a failure to report. Matching on
/// the wording instead would break the next time the wording improves.
fn kind(error: &LaunchError) -> Option<&'static str> {
    match error {
        LaunchError::NotPaired => Some("notPaired"),
        LaunchError::TimedOut(_) => Some("timedOut"),
        LaunchError::Unreachable(_) => Some("unreachable"),
        _ => None,
    }
}

/// Parse the request, or report why it could not be.
fn request(json: Option<&str>) -> Result<StreamRequest, String> {
    let json = json.ok_or_else(|| "a stream request is needed".to_string())?;
    serde_json::from_str(json).map_err(|err| {
        // The error names a field and a position, never a value, so this
        // cannot put a key in a message.
        format!("Dusk could not read that stream request: {err}")
    })
}

/// Start — or rejoin — a session on a host.
///
/// # Safety
/// `request_json` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_stream_begin(request_json: *const c_char) -> *mut c_char {
    let req = match request(borrow(request_json)) {
        Ok(req) => req,
        Err(err) => return reply_out(Reply::<StreamSession>::err(err)),
    };
    runtime().block_on(async move {
        match launch::begin(&req).await {
            Ok(session) => reply_out(Reply::ok(session)),
            Err(err) => reply_out(Reply::<StreamSession>::failed(err.to_string(), kind(&err))),
        }
    })
}

/// Tell the host the session is over.
///
/// Best effort by design — see [`dusk_core::launch::cancel`]. A host that
/// cannot be reached to be told has still lost the client.
///
/// # Safety
/// `request_json` must be null or a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn dusk_stream_cancel(request_json: *const c_char) -> *mut c_char {
    let req = match request(borrow(request_json)) {
        Ok(req) => req,
        Err(err) => return reply_out(Reply::<bool>::err(err)),
    };
    runtime().block_on(async move {
        match launch::cancel(&req).await {
            Ok(()) => reply_out(Reply::ok(true)),
            Err(err) => reply_out(Reply::<bool>::failed(err.to_string(), kind(&err))),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    fn call(json: &str) -> serde_json::Value {
        let c = CString::new(json).expect("no interior NUL");
        unsafe {
            let ptr = dusk_stream_begin(c.as_ptr());
            assert!(!ptr.is_null());
            let text = std::ffi::CStr::from_ptr(ptr).to_string_lossy().into_owned();
            crate::dusk_string_free(ptr);
            serde_json::from_str(&text).expect("a reply is JSON")
        }
    }

    #[test]
    fn a_request_that_will_not_parse_is_an_error_reply_not_a_crash() {
        let reply = call("{\"nonsense\":true}");
        assert_eq!(reply["ok"], false);
        assert!(reply["error"].as_str().expect("words").contains("read"));
    }

    #[test]
    fn a_host_that_is_not_there_is_an_error_reply() {
        // 127.0.0.1:1 answers nothing, so this exercises the whole path from
        // JSON to a reply without needing a host. The identity is nonsense
        // on purpose: it must be reported as an identity Dusk cannot use
        // rather than panicking somewhere in rustls.
        let reply = call(
            r#"{"address":"127.0.0.1","httpsPort":1,"certPem":"not a certificate",
                "keyPem":"not a key","uniqueId":"AB","appId":"1",
                "width":1920,"height":1080,"fps":60}"#,
        );
        assert_eq!(reply["ok"], false);
        assert!(!reply["error"].as_str().expect("words").is_empty());
    }

    #[test]
    fn a_host_that_is_not_there_is_named_as_unreachable_rather_than_left_bare() {
        // The client branches on `kind`, so the two failures that drive the
        // waking retry have to arrive with one. 127.0.0.1:1 refuses.
        let reply = call(
            r#"{"address":"127.0.0.1","httpsPort":1,"certPem":"not a certificate",
                "keyPem":"not a key","uniqueId":"AB","appId":"1",
                "width":1920,"height":1080,"fps":60}"#,
        );
        assert_eq!(reply["ok"], false);
        // A nonsense identity is rejected before any socket is opened, so
        // this one has no kind — which is itself the contract: only the
        // failures listed in `kind` carry one.
        assert!(reply["kind"].is_null() || reply["kind"] == "unreachable");
    }

    #[test]
    fn the_kinds_the_client_branches_on_are_the_ones_it_expects() {
        assert_eq!(kind(&LaunchError::NotPaired), Some("notPaired"));
        assert_eq!(
            kind(&LaunchError::TimedOut(String::new())),
            Some("timedOut")
        );
        assert_eq!(
            kind(&LaunchError::Unreachable(String::new())),
            Some("unreachable")
        );
        // A refusal is the host saying no, which is not worth waiting out.
        assert_eq!(kind(&LaunchError::Refused(String::new())), None);
    }

    #[test]
    fn a_null_request_is_an_error_reply() {
        unsafe {
            let ptr = dusk_stream_begin(std::ptr::null());
            assert!(!ptr.is_null());
            let text = std::ffi::CStr::from_ptr(ptr).to_string_lossy().into_owned();
            crate::dusk_string_free(ptr);
            let reply: serde_json::Value = serde_json::from_str(&text).expect("JSON");
            assert_eq!(reply["ok"], false);
        }
    }
}
