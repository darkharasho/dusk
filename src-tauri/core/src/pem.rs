//! PEM text, reduced to a form two machines can agree on.
//!
//! Lived in `sunshine::state_file` because that is where the first pair of
//! certificates needed comparing. Pairing by certificate hashes the same
//! text on both ends, so it has to be reachable without Sunshine — a client
//! has no state file to read.

/// A PEM reduced to a form that compares equal across line endings and hashes
/// the same everywhere: no `\r`, no trailing whitespace on any line, no
/// leading or trailing whitespace overall.
pub fn normalise_pem(pem: &str) -> String {
    pem.replace('\r', "")
        .lines()
        .map(str::trim_end)
        .collect::<Vec<_>>()
        .join("\n")
        .trim()
        .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn line_endings_and_edge_whitespace_do_not_change_the_result() {
        let windows = "-----BEGIN CERTIFICATE-----\r\nabc  \r\n-----END CERTIFICATE-----\r\n";
        let unix = "\n-----BEGIN CERTIFICATE-----\nabc\n-----END CERTIFICATE-----\n\n";
        assert_eq!(normalise_pem(windows), normalise_pem(unix));
    }
}
