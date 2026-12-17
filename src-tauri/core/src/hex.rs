//! Bytes as lowercase hex.
//!
//! Lived in `install::download` while the only thing that needed it was a
//! release asset's digest. Four callers later — two of them in the pairing
//! path, which is the half of Dusk that has to run on a phone — it is a leaf
//! of its own rather than a reason to carry a downloader.

pub fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write;
    bytes.iter().fold(String::new(), |mut out, b| {
        let _ = write!(out, "{b:02x}");
        out
    })
}

/// Bytes back out of hex, in either case.
///
/// `None` for anything that is not an even number of hex digits. Sunshine
/// answers the pairing handshake in hex and sometimes in uppercase, so this
/// cannot be case-sensitive.
pub fn unhex(text: &str) -> Option<Vec<u8>> {
    let text = text.trim();
    if text.len() % 2 != 0 {
        return None;
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&text[i..i + 2], 16).ok())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hex_is_lowercase_and_zero_padded() {
        assert_eq!(hex(&[0x00, 0x0f, 0xff]), "000fff");
    }

    #[test]
    fn the_known_sha256_of_abc_round_trips() {
        use sha2::{Digest, Sha256};
        let mut h = Sha256::new();
        h.update(b"abc");
        assert_eq!(
            hex(&h.finalize()),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }
}
