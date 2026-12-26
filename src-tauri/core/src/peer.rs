//! What one Dusk says to another, and the asking half of saying it.
//!
//! Newline-delimited JSON over TCP on a port of Dusk's own. Both halves of
//! every exchange are described by [`Message`]; what differs is which end
//! speaks first.
//!
//! The *asking* side is here because a machine that can only connect still
//! has to ask: it requests a pairing, reads the reply, and asks a host how
//! big its screen is and which Dusk it runs. None of that needs a window, a
//! listener or a host to be running on this machine.
//!
//! The *answering* side stays in the app crate. It needs a prompt to put in
//! front of someone, Sunshine to enter a PIN into, and this machine's own
//! screens to describe — none of which a client has.

use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;

use crate::account::Proof;

/// Clear of Sunshine's own ports (47984–48010) and of anything common.
pub const PORT: u16 = 47850;

/// Long enough to walk to the other machine, short enough that a forgotten
/// request does not sit there indefinitely. Inside Moonlight's own pairing
/// timeout, so the client is still waiting when the answer comes.
pub const ANSWER_TIMEOUT: Duration = Duration::from_secs(90);

/// How long the connecting side waits on each line of an answer: the most
/// a host that took the request can take over it. Checking the account
/// with GitHub and then offering the PIN for as long as the client may take
/// to send its own request is one path; asking the person and then the
/// same is the other, and the longer. Not shorter than either, because a
/// reply that times out is reported as the host having gone, and that
/// stops the client, which may have been seconds from pairing.
///
/// The client's own pairing timeout is what really bounds a pairing: the
/// ask is dropped the moment the client finishes, however it finishes.
const REPLY_TIMEOUT: Duration =
    Duration::from_secs(ANSWER_TIMEOUT.as_secs() + PIN_WINDOW.as_secs() + 10);

/// How long the connecting side waits on a reply to a pairing by
/// certificate. The host checks the account with GitHub, writes its file
/// and may restart before it replies, which takes up to about forty
/// seconds; a host that takes the request and says nothing for longer
/// than that is not going to, and the PIN path is waiting behind this.
const CERT_REPLY_TIMEOUT: Duration = Duration::from_secs(90);

/// The longest line read from a peer, 16 KiB. A request is small, but a
/// certificate pairing carries PEM certificates and a signature; some reads
/// allow a multiple of this.
pub const MAX_LINE: usize = 16 * 1024;

/// What a Dusk says to a request it does not know, as every version has.
pub const UNDERSTOOD_NOTHING: &str = "Dusk did not understand that request.";

/// Pairing waits on a person walking to another machine and typing four
/// digits, so it gets a generous budget.
///
/// A protocol budget rather than a client's setting: the host's own
/// [`PIN_WINDOW`] is derived from it, so both ends have to agree. The
/// desktop's moonlight-qt wrapper re-exports it to time its own `pair` run.
pub const PAIR_TIMEOUT: Duration = Duration::from_secs(120);

/// How long the host keeps offering the PIN while the client gets ready.
///
/// This was five seconds, and five seconds is not enough. The client is a
/// Qt application that has to start, initialise, resolve the host and send
/// its pairing request, and [`crate::moonlight::cli`] allows it two minutes
/// to do all that. Sunshine refuses a PIN nobody is waiting on yet, so the
/// host would exhaust its five attempts, report "that PIN was not accepted",
/// and — because declining makes the connecting side return — *kill the
/// client it was waiting for*. A pairing that would have worked was aborted
/// by the machine that was supposed to be completing it.
///
/// Thirty seconds was the first attempt at this and was still too short.
/// Measured on a machine with several virtual interfaces, a cold client
/// spends minutes before it pairs: it wakes the host on every address it can
/// think of — around fifty packets across ZeroTier, Tailscale, two LAN
/// addresses and IPv6 multicast — then browses mDNS, then asks for
/// `serverinfo`. Only then does it pair. The tell was that the *second*
/// attempt always worked, because by then it was warm.
///
/// So this is not a number of its own any more. The host waits as long as
/// the client is allowed to take, less a moment to report the failure
/// before the client gives up on its own. Any value picked independently is
/// a value that can drift back under the client's.
pub const PIN_WINDOW: Duration = Duration::from_secs(PAIR_TIMEOUT.as_secs() - 10);

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Message {
    Pair {
        pin: String,
        name: String,
        /// Present when the asking machine is signed in: its signature over
        /// the PIN, which lets a machine on the same account skip the prompt.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        proof: Option<Proof>,
    },
    /// Pair by certificate, with no PIN: the asking machine's certificate and
    /// a signature proving it speaks for the account. Only ever sent signed in.
    PairCert {
        name: String,
        cert: String,
        proof: Proof,
    },
    /// The host's side of a certificate pairing: its own certificate, the id
    /// to pair under, whether it is ready to be streamed from, and its proof.
    Paired {
        server_cert: String,
        uniqueid: String,
        ready: bool,
        proof: Proof,
    },
    Waiting,
    Accepted,
    Declined {
        reason: String,
    },
    /// What size is the screen being streamed? Nothing secret: it is the
    /// size every stream from this machine already shows.
    Display {
        /// The asking machine's screen, in real pixels.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        screen: Option<Size>,
    },
    DisplaySize {
        width: u32,
        height: u32,
        /// How many screens a stream from here can be switched between.
        /// New in 0.3.40; older ones say nothing, and the overlay then
        /// cannot know.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        displays: Option<u32>,
        /// Which OS the host runs, as `std::env::consts::OS` names it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        os: Option<String>,
    },
    /// Which machine is this?
    ///
    /// Asked so the grid can be the machines on your account rather than
    /// whatever is advertising on the network. The account's machine list is
    /// keyed by machine id and carries no addresses, so something has to
    /// join the two, and a name will not do it: this Mac is `Michaels-Mini`
    /// on the account and advertises itself over mDNS as
    /// `Michaels-Mac-mini.local.`. The id is the key the list is already
    /// built on.
    Identify,
    /// Nothing secret. The id's public half is already published to the
    /// account's machine list, and the name is what the machine calls itself
    /// on the network. A machine that is signed out has no id and says so,
    /// which reads as "not one of yours" rather than as an error.
    Identity {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        machine: Option<String>,
        name: String,
        /// This machine's Dusk version. New in 0.3.36; older ones say nothing.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        version: Option<String>,
        /// It can update itself with nobody at it.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        remote_update: bool,
    },
    /// Update yourself: asked by another machine on the same account.
    Update {
        at: u64,
        /// The asking machine is streaming from this one.
        #[serde(default)]
        streaming: bool,
        proof: Proof,
    },
    /// A newer release is going in, and Dusk restarts into it.
    Updating {
        version: String,
    },
    UpToDate,
}

/// What another machine's Dusk said about itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Identified {
    pub machine: Option<String>,
    pub name: String,
    pub dusk: Option<crate::model::DuskInfo>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Size {
    pub width: u32,
    pub height: u32,
}

// --------------------------------------------------------------- connecting

/// How asking another Dusk went.
#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    /// No Dusk there. Fall back to showing the PIN.
    NoPeer,
    Accepted,
    Declined(String),
}

/// Ask the Dusk at `address` to enter `pin`. `on_waiting` runs once someone
/// on the other end is being asked, so the UI can say so.
///
/// `name` is what the host files the pairing under and shows the person it
/// asks. Passed in rather than taken from [`host_name`] because the asking
/// machine is not always one that has a useful one: every iPhone calls
/// itself `localhost`, and a real Windows host duly filed the phone as
/// "localhost". A desktop passes its own host name and nothing changes.
pub async fn ask(
    address: &str,
    pin: &str,
    name: &str,
    proof: Option<Proof>,
    on_waiting: impl FnOnce(),
) -> Outcome {
    ask_at(address, PORT, pin, name, proof, on_waiting).await
}

pub async fn ask_at(
    address: &str,
    port: u16,
    pin: &str,
    name: &str,
    proof: Option<Proof>,
    on_waiting: impl FnOnce(),
) -> Outcome {
    let connect = TcpStream::connect((address, port));
    let Ok(Ok(stream)) = tokio::time::timeout(Duration::from_secs(3), connect).await else {
        return Outcome::NoPeer;
    };
    let (read, mut write) = stream.into_split();
    let request = Message::Pair {
        pin: pin.to_string(),
        name: name.to_string(),
        proof,
    };
    if send(&mut write, &request).await.is_err() {
        return Outcome::NoPeer;
    }

    let mut lines = BufReader::new(read.take(MAX_LINE as u64 * 4)).lines();
    let mut on_waiting = Some(on_waiting);
    loop {
        let next = tokio::time::timeout(REPLY_TIMEOUT, lines.next_line());
        let line = match next.await {
            Ok(Ok(Some(line))) => line,
            // Something answered on the port and then went away without a
            // verdict. Not a Dusk worth waiting on.
            _ if on_waiting.is_some() => return Outcome::NoPeer,
            _ => return Outcome::Declined("The other machine stopped answering.".into()),
        };
        match serde_json::from_str::<Message>(&line) {
            Ok(Message::Waiting) => {
                if let Some(f) = on_waiting.take() {
                    f();
                }
            }
            Ok(Message::Accepted) => return Outcome::Accepted,
            Ok(Message::Declined { reason }) => return Outcome::Declined(reason),
            _ if on_waiting.is_some() => return Outcome::NoPeer,
            _ => return Outcome::Declined("The other machine answered something odd.".into()),
        }
    }
}

/// How asking another Dusk to pair by certificate went.
#[derive(Debug, PartialEq, Eq)]
pub enum CertOutcome {
    /// No Dusk there, or one that could not take the request. Fall back to
    /// the PIN.
    NoPeer,
    /// The host trusts this machine's certificate now. `ready` is false
    /// while it waits for a stream to end before it can stream to us.
    Paired {
        server_cert: String,
        uniqueid: String,
        ready: bool,
        proof: Proof,
    },
    Declined(String),
}

/// Ask the Dusk at `address` to pair by certificate, with `request` a
/// [`Message::PairCert`].
///
/// Only a refusal the host put into words is `Declined`. Everything else is
/// `NoPeer`: a Dusk too old to know the request reads only part of a line
/// this long and may reset the connection before it says anything.
pub async fn ask_cert(address: &str, request: Message) -> CertOutcome {
    ask_cert_at(address, PORT, request).await
}

pub async fn ask_cert_at(address: &str, port: u16, request: Message) -> CertOutcome {
    let connect = TcpStream::connect((address, port));
    let Ok(Ok(stream)) = tokio::time::timeout(Duration::from_secs(3), connect).await else {
        return CertOutcome::NoPeer;
    };
    let (read, mut write) = stream.into_split();
    if send(&mut write, &request).await.is_err() {
        return CertOutcome::NoPeer;
    }

    let mut lines = BufReader::new(read.take(MAX_LINE as u64 * 4)).lines();
    let Ok(Ok(Some(line))) = tokio::time::timeout(CERT_REPLY_TIMEOUT, lines.next_line()).await
    else {
        return CertOutcome::NoPeer;
    };
    match serde_json::from_str::<Message>(&line) {
        Ok(Message::Paired {
            server_cert,
            uniqueid,
            ready,
            proof,
        }) => CertOutcome::Paired {
            server_cert,
            uniqueid,
            ready,
            proof,
        },
        Ok(Message::Declined { reason }) => CertOutcome::Declined(reason),
        _ => CertOutcome::NoPeer,
    }
}

/// What a host says about the screens a stream from it shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HostScreen {
    /// The size to stream at.
    pub size: (u32, u32),
    /// How many screens the stream can be switched between, if it said.
    pub displays: Option<u32>,
    /// Which OS it runs, if it said one Dusk knows.
    pub os: Option<HostOs>,
}

/// The OS a host runs, as far as a stream from it needs to know.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum HostOs {
    Linux,
    Windows,
    Macos,
}

impl HostOs {
    /// The name a host gave, or `None` for one this Dusk does not know.
    fn named(name: &str) -> Option<HostOs> {
        match name {
            "linux" => Some(HostOs::Linux),
            "windows" => Some(HostOs::Windows),
            "macos" => Some(HostOs::Macos),
            _ => None,
        }
    }
}

/// Ask the Dusk at `address` what size to stream at, telling it the size of
/// the screen here. `None` when there is no Dusk there, or one too old to
/// say. Kept short: a stream is waiting.
pub async fn display_size(address: &str, screen: Option<(u32, u32)>) -> Option<HostScreen> {
    display_size_at(address, PORT, screen).await
}

/// How long the asking side waits, for the connection and then for the
/// reply. The same two seconds in every released Dusk, which is why the
/// host's own wait for its screen has to fit well inside it.
pub const DISPLAY_BUDGET: Duration = Duration::from_secs(2);

pub async fn display_size_at(
    address: &str,
    port: u16,
    screen: Option<(u32, u32)>,
) -> Option<HostScreen> {
    let budget = DISPLAY_BUDGET;
    let connect = TcpStream::connect((address, port));
    let stream = tokio::time::timeout(budget, connect).await.ok()?.ok()?;
    let (read, mut write) = stream.into_split();
    let screen = screen.map(|(width, height)| Size { width, height });
    send(&mut write, &Message::Display { screen }).await.ok()?;
    let mut lines = BufReader::new(read.take(MAX_LINE as u64)).lines();
    let line = tokio::time::timeout(budget, lines.next_line())
        .await
        .ok()?
        .ok()??;
    match serde_json::from_str::<Message>(&line).ok()? {
        // Nothing streams at a size like 0x0 or 100000 wide; a host saying
        // so is broken, and a fixed size serves better than believing it.
        Message::DisplaySize {
            width,
            height,
            displays,
            os,
        } if (320..=15360).contains(&width) && (240..=8640).contains(&height) => {
            Some(HostScreen {
                size: (width, height),
                // Sunshine switches on F1..F12, so a count past that, or
                // none at all, is not one to offer.
                displays: displays.filter(|n| (1..=12).contains(n)),
                os: os.as_deref().and_then(HostOs::named),
            })
        }
        _ => None,
    }
}

/// Who is the Dusk at `address`?
///
/// `None` when nothing answers, or when a Dusk too old to know the question
/// does. That is not a failure: a machine Dusk cannot identify is simply one
/// the grid cannot claim as yours, which is the honest answer rather than a
/// guess from its name.
pub async fn identify(address: &str) -> Option<Identified> {
    identify_at(address, PORT).await
}

pub async fn identify_at(address: &str, port: u16) -> Option<Identified> {
    // Asked on the poll tick for every machine, so it must never be the slow
    // part of one. A machine that does not answer in two seconds is one the
    // grid shows as it did before.
    let budget = Duration::from_secs(2);
    let connect = TcpStream::connect((address, port));
    let stream = tokio::time::timeout(budget, connect).await.ok()?.ok()?;
    let (read, mut write) = stream.into_split();
    send(&mut write, &Message::Identify).await.ok()?;
    let mut lines = BufReader::new(read.take(MAX_LINE as u64)).lines();
    let line = tokio::time::timeout(budget, lines.next_line())
        .await
        .ok()?
        .ok()??;
    match serde_json::from_str::<Message>(&line).ok()? {
        Message::Identity {
            machine,
            name,
            version,
            remote_update,
        } => Some(Identified {
            machine,
            name,
            dusk: version.map(|version| crate::model::DuskInfo {
                version,
                remote_update,
            }),
        }),
        _ => None,
    }
}

/// What asking another machine to update found.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum UpdateOutcome {
    Updating { version: String },
    UpToDate,
}

pub async fn ask_update_at(
    address: &str,
    port: u16,
    request: &Message,
) -> Result<UpdateOutcome, String> {
    let gone = || "That machine didn't answer.".to_string();
    let connect = TcpStream::connect((address, port));
    let stream = tokio::time::timeout(Duration::from_secs(5), connect)
        .await
        .map_err(|_| gone())?
        .map_err(|_| gone())?;
    let (read, mut write) = stream.into_split();
    send(&mut write, request).await.map_err(|_| gone())?;
    let mut lines = BufReader::new(read.take(MAX_LINE as u64)).lines();
    // The host checks the account, and then GitHub for a release, before it
    // answers.
    let line = tokio::time::timeout(Duration::from_secs(60), lines.next_line())
        .await
        .map_err(|_| gone())?
        .map_err(|_| gone())?
        .ok_or_else(gone)?;
    match serde_json::from_str::<Message>(&line).map_err(|_| gone())? {
        Message::Updating { version } => Ok(UpdateOutcome::Updating { version }),
        Message::UpToDate => Ok(UpdateOutcome::UpToDate),
        Message::Declined { reason } if reason == UNDERSTOOD_NOTHING => {
            Err("That machine's Dusk is too old to be updated from here.".into())
        }
        Message::Declined { reason } => Err(reason),
        _ => Err(gone()),
    }
}

// ------------------------------------------------------------------ helpers

/// The host part of an address as the grid stores it, which may carry
/// Sunshine's port: `10.0.0.5:47989`, `[fe80::1]:47989`, or bare.
pub fn host_part(address: &str) -> &str {
    if let Some(rest) = address.strip_prefix('[') {
        return rest.split(']').next().unwrap_or(rest);
    }
    match address.matches(':').count() {
        1 => address.split(':').next().unwrap_or(address),
        // Bare IPv6 has several colons and no port to strip.
        _ => address,
    }
}

pub async fn send(
    write: &mut tokio::net::tcp::OwnedWriteHalf,
    message: &Message,
) -> std::io::Result<()> {
    let mut line = serde_json::to_vec(message).map_err(std::io::Error::other)?;
    line.push(b'\n');
    write.write_all(&line).await
}

pub fn valid_pin(pin: &str) -> bool {
    pin.len() == 4 && pin.bytes().all(|b| b.is_ascii_digit())
}

/// A machine name fit to put in front of someone: printable, trimmed, short.
pub fn clean_name(name: &str) -> Option<String> {
    let cleaned: String = name.chars().filter(|c| !c.is_control()).take(64).collect();
    let cleaned = cleaned.trim().to_string();
    (!cleaned.is_empty()).then_some(cleaned)
}

pub fn host_name() -> String {
    gethostname::gethostname()
        .to_string_lossy()
        .trim_end_matches(".local")
        .to_string()
}

#[cfg(test)]
mod budget_tests {
    use super::*;

    #[test]
    fn the_host_waits_long_enough_for_a_client_that_is_slow_to_start() {
        // The bug this replaces: the host gave up on the PIN after five
        // seconds while the client had two minutes to send its request, so
        // the host aborted pairings that were still getting under way.
        // Whatever these numbers become, the host must not be the first to
        // give up.
        // Measured: a cold client on a machine with several virtual
        // interfaces took minutes to get as far as pairing, and only the
        // second attempt ever worked because it was warm by then.
        assert!(
            PIN_WINDOW >= Duration::from_secs(60),
            "a cold client spends a long time discovering before it pairs"
        );
        assert!(
            PIN_WINDOW < PAIR_TIMEOUT,
            "the client, not the host, decides when pairing has failed"
        );
    }

    #[test]
    fn the_client_waits_out_a_host_that_restarts_before_answering() {
        // The host may restart itself before it replies, which takes up to
        // about forty seconds.
        assert!(CERT_REPLY_TIMEOUT >= Duration::from_secs(45));
    }

    #[test]
    fn the_client_outwaits_everything_the_host_may_do_with_a_pin_request() {
        // A reply that times out is taken as the host having gone, which
        // stops the client. So it must not time out while the host is still
        // within its own limits: the person's answer and then the PIN
        // window, or the GitHub check and then the PIN window.
        assert!(REPLY_TIMEOUT > ANSWER_TIMEOUT + PIN_WINDOW);
        assert!(REPLY_TIMEOUT > crate::account::github::TIMEOUT + PIN_WINDOW);
    }
}
