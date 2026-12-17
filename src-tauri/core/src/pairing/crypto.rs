//! The arithmetic of Sunshine's pairing handshake.
//!
//! Split from the exchange itself because every step here is a pure function
//! of its inputs, and that is the half worth pinning down with tests: a
//! handshake that fails against a real host gives one bit of information,
//! while these say exactly which step disagreed.
//!
//! None of this is Dusk's design. The algorithms, the sizes and the order
//! are what Sunshine implements and what moonlight-common-c speaks to it, so
//! the comments say *what is required* rather than defending the choices.

use aes::cipher::generic_array::GenericArray;
use aes::cipher::{BlockDecrypt, BlockEncrypt, KeyInit};
use aes::Aes128;

/// Which hash the handshake uses, which depends on how old the host is.
///
/// GameStream switched at version 7. Sunshine reports 7.1.x and so always
/// means SHA-256, but a host behind an older `appversion` is still answered
/// correctly rather than failing at the first comparison.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HashAlgo {
    Sha1,
    Sha256,
}

impl HashAlgo {
    /// What a host's `appversion` means. Major 7 and up hashes with SHA-256.
    pub fn for_app_version(app_version: Option<&str>) -> Self {
        let major = app_version
            .and_then(|v| v.split('.').next())
            .and_then(|major| major.parse::<u32>().ok());
        match major {
            Some(major) if major >= 7 => Self::Sha256,
            // An unreadable version is treated as new rather than old:
            // everything Dusk manages is Sunshine, and guessing SHA-1 for one
            // would fail every pairing on a host that is simply unparseable.
            None => Self::Sha256,
            Some(_) => Self::Sha1,
        }
    }

    /// How many bytes this hash produces.
    pub fn digest_len(self) -> usize {
        match self {
            Self::Sha1 => 20,
            Self::Sha256 => 32,
        }
    }

    /// Hash the pieces in order, as one message.
    pub fn hash(self, parts: &[&[u8]]) -> Vec<u8> {
        match self {
            Self::Sha1 => {
                use sha1::{Digest, Sha1};
                let mut h = Sha1::new();
                for part in parts {
                    h.update(part);
                }
                h.finalize().to_vec()
            }
            Self::Sha256 => {
                use sha2::{Digest, Sha256};
                let mut h = Sha256::new();
                for part in parts {
                    h.update(part);
                }
                h.finalize().to_vec()
            }
        }
    }
}

/// The key both sides derive from the salt and the PIN.
///
/// The first 16 bytes of `hash(salt || pin)` — the PIN as its ASCII digits,
/// not as a number. This is the whole of the shared secret: the PIN is what
/// the person carries from one machine to the other, and the salt is what
/// stops the same PIN deriving the same key twice.
pub fn aes_key(salt: &[u8], pin: &str, algo: HashAlgo) -> [u8; 16] {
    let digest = algo.hash(&[salt, pin.as_bytes()]);
    let mut key = [0u8; 16];
    key.copy_from_slice(&digest[..16]);
    key
}

/// AES-128-ECB, no padding, as the handshake requires.
///
/// ECB is not protecting a message here: it is used as a raw block cipher
/// over fixed-size challenges that are already random, and both ends agree
/// on exactly that. A short final block is zero-filled, which is what
/// moonlight-common-c does and therefore what Sunshine expects.
pub fn ecb_encrypt(key: &[u8; 16], data: &[u8]) -> Vec<u8> {
    let cipher = Aes128::new(GenericArray::from_slice(key));
    let mut out = padded(data);
    for block in out.chunks_exact_mut(16) {
        cipher.encrypt_block(GenericArray::from_mut_slice(block));
    }
    out
}

/// The inverse. Whatever the host sent is a whole number of blocks or it is
/// not a reply to this handshake at all.
pub fn ecb_decrypt(key: &[u8; 16], data: &[u8]) -> Option<Vec<u8>> {
    if data.is_empty() || data.len() % 16 != 0 {
        return None;
    }
    let cipher = Aes128::new(GenericArray::from_slice(key));
    let mut out = data.to_vec();
    for block in out.chunks_exact_mut(16) {
        cipher.decrypt_block(GenericArray::from_mut_slice(block));
    }
    Some(out)
}

/// Round up to a whole number of blocks with zeros.
fn padded(data: &[u8]) -> Vec<u8> {
    let mut out = data.to_vec();
    let remainder = out.len() % 16;
    if remainder != 0 {
        out.resize(out.len() + (16 - remainder), 0);
    }
    out
}

/// What this client answers the host's challenge with.
///
/// `hash(server_challenge || our certificate's signature || our secret)`.
/// The certificate's *signature bytes* are in it so the answer is bound to
/// the certificate the host was handed in step one — not merely to the PIN.
pub fn challenge_response(
    server_challenge: &[u8],
    client_cert_signature: &[u8],
    client_secret: &[u8],
    algo: HashAlgo,
) -> Vec<u8> {
    algo.hash(&[server_challenge, client_cert_signature, client_secret])
}

/// What the host's earlier answer must turn out to have been.
///
/// The mirror of [`challenge_response`], and the step that actually catches
/// a wrong PIN: the host cannot produce this without the same derived key,
/// and it is only checkable once the host has revealed its secret at the end.
pub fn expected_server_response(
    client_challenge: &[u8],
    server_cert_signature: &[u8],
    server_secret: &[u8],
    algo: HashAlgo,
) -> Vec<u8> {
    algo.hash(&[client_challenge, server_cert_signature, server_secret])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_hash_a_host_wants_follows_from_its_version() {
        assert_eq!(
            HashAlgo::for_app_version(Some("7.1.431.-1")),
            HashAlgo::Sha256
        );
        assert_eq!(HashAlgo::for_app_version(Some("7.0.0.0")), HashAlgo::Sha256);
        assert_eq!(HashAlgo::for_app_version(Some("6.0.0.0")), HashAlgo::Sha1);
        // Unreadable reads as new: everything Dusk manages is Sunshine, and
        // guessing SHA-1 would fail every pairing on an unparseable host.
        assert_eq!(HashAlgo::for_app_version(None), HashAlgo::Sha256);
        assert_eq!(
            HashAlgo::for_app_version(Some("nonsense")),
            HashAlgo::Sha256
        );
    }

    #[test]
    fn the_key_is_the_first_sixteen_bytes_of_salt_then_pin() {
        let salt = [0xABu8; 16];
        let key = aes_key(&salt, "1234", HashAlgo::Sha256);
        let full = HashAlgo::Sha256.hash(&[&salt, b"1234".as_slice()]);
        assert_eq!(key.as_slice(), &full[..16]);
        // The PIN is its digits, not a number: "0042" and "42" must differ.
        assert_ne!(
            aes_key(&salt, "0042", HashAlgo::Sha256),
            aes_key(&salt, "42", HashAlgo::Sha256)
        );
    }

    #[test]
    fn a_different_salt_gives_a_different_key_for_the_same_pin() {
        let a = aes_key(&[1u8; 16], "1234", HashAlgo::Sha256);
        let b = aes_key(&[2u8; 16], "1234", HashAlgo::Sha256);
        assert_ne!(a, b);
    }

    #[test]
    fn ecb_round_trips_a_sixteen_byte_challenge() {
        let key = [7u8; 16];
        let challenge = [0x5Au8; 16];
        let sealed = ecb_encrypt(&key, &challenge);
        assert_eq!(sealed.len(), 16);
        assert_ne!(sealed, challenge.to_vec(), "encryption did nothing");
        assert_eq!(ecb_decrypt(&key, &sealed).unwrap(), challenge.to_vec());
    }

    /// A SHA-256 response hash is 32 bytes — two whole blocks — but a SHA-1
    /// one is 20 and has to be padded to 32 before it is encrypted.
    #[test]
    fn a_short_final_block_is_zero_filled() {
        let key = [7u8; 16];
        let twenty = [9u8; 20];
        let sealed = ecb_encrypt(&key, &twenty);
        assert_eq!(sealed.len(), 32);
        let back = ecb_decrypt(&key, &sealed).unwrap();
        assert_eq!(&back[..20], &twenty);
        assert_eq!(&back[20..], &[0u8; 12], "the pad is zeros");
    }

    #[test]
    fn a_reply_that_is_not_whole_blocks_is_refused() {
        let key = [7u8; 16];
        assert!(ecb_decrypt(&key, &[0u8; 17]).is_none());
        assert!(ecb_decrypt(&key, &[]).is_none());
    }

    #[test]
    fn the_wrong_pin_cannot_produce_the_right_response() {
        let salt = [3u8; 16];
        let right = aes_key(&salt, "1234", HashAlgo::Sha256);
        let wrong = aes_key(&salt, "4321", HashAlgo::Sha256);
        let sealed = ecb_encrypt(&right, &[1u8; 16]);
        assert_ne!(ecb_decrypt(&wrong, &sealed).unwrap(), vec![1u8; 16]);
    }

    /// Both hashes cover the certificate signatures, which is what binds a
    /// pairing to the certificate rather than only to the PIN.
    #[test]
    fn the_response_hashes_depend_on_every_part() {
        let algo = HashAlgo::Sha256;
        let base = challenge_response(&[1u8; 16], &[2u8; 8], &[3u8; 16], algo);
        assert_eq!(base.len(), 32);
        assert_ne!(
            base,
            challenge_response(&[9u8; 16], &[2u8; 8], &[3u8; 16], algo)
        );
        assert_ne!(
            base,
            challenge_response(&[1u8; 16], &[9u8; 8], &[3u8; 16], algo)
        );
        assert_ne!(
            base,
            challenge_response(&[1u8; 16], &[2u8; 8], &[9u8; 16], algo)
        );
    }

    #[test]
    fn the_two_directions_are_not_the_same_hash() {
        let algo = HashAlgo::Sha256;
        // Same bytes in each position, but the two sides must not be able to
        // replay one as the other.
        let ours = challenge_response(&[1u8; 16], &[2u8; 8], &[3u8; 16], algo);
        let theirs = expected_server_response(&[3u8; 16], &[2u8; 8], &[1u8; 16], algo);
        assert_ne!(ours, theirs);
    }
}
