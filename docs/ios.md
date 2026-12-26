# Dusk on iPhone and iPad

`docs/architecture.md` is the plan for Dusk itself; this is the plan for the
one platform that cannot host. `ios/README.md` is the directory's own
build-and-run notes. Everything stated here as a fact was measured on real
hardware — a Mac mini and a Bazzite box, both running Sunshine — and the
measurement is given rather than the conclusion alone, because several of the
conclusions were wrong the first time.

## What it is for

Remote desktop before gaming. That ordering is the whole brief and it decides
the priorities below: a desktop that does not fill the panel is the feature
missing rather than a rough edge, so a screen the shape of the device matters
more than frame pacing does.

A client, never a host. iOS cannot capture other apps' screens, so the device
grid shows your machines and this device is not one of them.

## Where it stands

Working and proved on hardware:

- **`dusk-core`** — the platform-independent half, ~4.3k lines, no Tauri.
  Host records, the GameStream queries, the wire protocol to another Dusk and
  the asking side of it, pairing, and the rustls clients. Builds clean for
  `aarch64-apple-ios` and `aarch64-apple-ios-sim`.
- **`dusk-ffi`** — a C ABI over it. JSON crosses the boundary; blocking calls;
  one tokio runtime for the process. `build-xcframework.sh` produces a
  two-slice `DuskFFI.xcframework`.
- **`DuskKit`** — the Swift side. `Dusk` (an actor over the ABI), `HostBrowser`
  (Bonjour), `IdentityStore` (Keychain), `HostRegistry` (what a grid binds to).
  26 tests against the real bridge.
- **Pairing, all the way to Swift** — Sunshine's own `/pair` handshake in core,
  through the C ABI, wrapped in `Dusk.pair`. Proved against a real host from
  the Swift side: a correct PIN pairs and the host then answers that
  certificate as paired on a fresh connection, and a wrong one arrives as
  `DuskError.wrongPin` rather than a timeout. `PairedHosts` remembers which
  machines this device has paired with.
- **The grid** — React, the phone build of the desktop's UI
  (`src/phone/`), inside a Capacitor shell with `DuskPlugin` forwarding onto
  DuskKit. Your machines first, then other machines on this network, and a
  Settings screen with Account and About.
- **Signing in, and pairing with no PIN** — the same scheme as the desktop
  and unchanged on the wire, so a host already out there accepts it without
  an update. See "The account on a phone" below.
- **A screen the client's shape, on a Wayland host** — `vkms` plus
  `kscreen-doctor`, driven end to end through the shipped build: a client asks
  for 2388x1668, the host answers 2384x1668 and its virtual output becomes that.

## What is left, in order

The ordering is dependency, not preference.

### 1. The stream

The bulk of the remaining work, and deliberately last.

**Fork moonlight-ios and reskin it** rather than embed moonlight-common-c: the
fork already has VideoToolbox decode, GameController input, touch controls and
an overlay. The cost is that the fork is Objective-C and Swift that Dusk did
not write.

Note what pairing in core bought here. Before it, the fork was also the only
way to *pair* on iOS, which forced it earlier in the order than its size
deserved. It no longer is.

### 2. Touch as a desktop input

A desktop being read is not a game, and this is where the remote-desktop
framing stops being a slogan. A trackpad-style indirect pointer, text input
that does not fight the on-screen keyboard, and something sane for
right-click. None of this is streaming work and none of it is in the fork.

## The account on a phone

A phone takes part in the desktop's scheme exactly as it is: it signs its
pairing request with its own key, and the host checks that signature against
the account's machine list. Nothing new goes over the wire, so a host running
a Dusk from before any of this accepts one of these pairings.

**The orchestration is shared, not copied.** What was the desktop's
`account::AccountState` is now `dusk_core::account::session::AccountSession`,
with the keystore supplied rather than assumed. Every rule in it had to hold
on a phone too — never minting a replacement identity when the keystore
merely cannot be read, keeping the same machine id across signing in again,
noticing a token that has lapsed rather than reporting every machine as a
stranger — and a second copy of those rules is a second place to get them
wrong. The first time one of them was got wrong it cost two machines their
entries on the account.

**The phone's entry says it is a client.** A machine's entry on the account
gains `client: true`, written only by a device that can never host. A grid
skips those: nothing can be streamed from a phone, so a card for one would
offer a stream that cannot exist. The field is omitted when false, so a
desktop's entry is byte-for-byte what it always was, and an older Dusk
ignores a field it has never heard of — it will show a card for the phone
with no address until it is updated, which is cosmetic and nothing else.

**Secrets never leave the native layer.** Every bridge call takes the stored
sign-in as an opaque blob and hands back a new one when it changed; the blob
holds the token and both private keys and lives in the Keychain,
`WhenUnlockedThisDeviceOnly`, in the data-protection keychain. `AccountState`
— the whole of what the page is given — has no token and no key in it, and
there is no call that would hand one over.

**Pairing is attempted once per machine.** The grid polls every two seconds; a
machine that answers "use a PIN" is never asked again, because nothing about
that changes on a timer and a loop of refusals at a stranger's machine is the
opposite of pairing quietly. One that failed for a reason that may pass is
tried again after a minute.

## Decisions already made

**Bonjour, not the Rust `discovery` module.** `mdns-sd` opens raw multicast
sockets, which on iOS needs `com.apple.developer.networking.multicast` — an
entitlement Apple grants by application and review. `NWBrowser` needs none and
finds the same hosts, because Sunshine advertises an ordinary Bonjour service.
Only the service type is shared between the two.

**JSON across the C ABI, not a modelled one.** Everything core returns already
derives `Serialize`; restating each type in C and keeping the two in step buys
nothing.

**Blocking calls.** `dusk-ffi` owns the runtime and every call blocks. `Dusk`
is an actor, so the `await` at each call site makes it visible that a probe is
not main-thread work.

**This device mints its own identity.** `moonlight/identity.rs` always said
ownership would flip at the embedded-client swap; on iOS it is flipped from
the start. Mint once and keep it in the Keychain — a second identity is a
second client to every host and has to pair again.

**EC certificates are fine.** `generate` mints P-256, and Sunshine stores and
matches it: a minted identity paired with a real host and read back as paired.
No RSA fallback is needed, which was an open question long enough to be worth
recording as closed.

## What the host has to be able to do

The thing that matters most for remote desktop is a **host** capability, and
no client work reaches it. Measured:

| Host | A stream the shape of a phone or tablet? |
|---|---|
| Windows + virtual display driver | Yes, to any mode in `virtual_screen::MODES` |
| Linux on Wayland | Yes, via `vkms` + `kscreen-doctor` — see `host::virtual_output` |
| Linux on X11 | Yes, to any size — it scales the framebuffer |
| macOS | **No.** `enable` says so outright |

In every case only when `virtual_screen` is switched on; with it off,
`peer::display_answer` returns the host's own monitor and ignores what the
client asked. Both test machines answered 3440x1440 — their monitor — to an
iPhone's 2.17:1 and an iPad's 1.43:1 alike until it was turned on.

`MODES` now lists the current iPad and iPhone panels. Before that the closest
mode for an 11-inch iPad was 2256x1504, 3:2 against its 1.43, so every tablet
streamed with bars.

**A Mac host cannot do this at all.** For anyone whose only host is a Mac, the
client-side fallback — fit, pan, or crop on the device — is the whole of what
they get, and it is not in the plan above. Worth deciding before someone with
a Mac mini tries this and concludes it is broken.

## Open questions

- **The polkit prompt has never run.** `virtual_output::load_module` is
  unit-tested and nothing more. `pkexec` from a process with no session
  often cannot reach an authentication agent, so a host set up over SSH may
  not be able to turn this on at all. Needs a run from a terminal on the
  host itself.
- **Whether Plasma keeps the virtual output across a session.** Unmeasured.
  If it does not, enabling has to survive a logout, and nothing does that yet.
- **60Hz.** The virtual output's mode is 60Hz, so a client asking for more is
  told pacing is disabled and gets 60. Right for a desktop being read, wrong
  for a game. If this is ever aimed at games the rate has to come from the
  client rather than be a constant.
- **Distribution.** Embedding moonlight-common-c means shipping GPLv3 under
  Apple's App Store terms, which the FSF reads as incompatible. AltStore
  sidesteps it; TestFlight defers it entirely and is the right first move.
  Nothing above is blocked on deciding this.

## What bit, and should not bite twice

Recorded because each cost real time and none is guessable.

- **`kscreen-doctor` exits 0 when it refuses**, printing the refusal to
  stdout. The exit status does not tell you a call did nothing.
- **A custom mode cannot be removed while the output is using one**, and
  **nothing applies to a disabled output at all**. So parking is: enable,
  move off the custom mode, remove, disable — in that order, each step
  refused unless the one before it happened.
- **Custom modes are prepended**, so the first listed mode is not the
  connector's own. The `!` marker identifies that one.
- **Custom modes are listed on the lines after their heading**, not on it.
  Counting the heading line found zero every time, so nothing was removed and
  they accumulated — five identical modes on one output before it surfaced.
- **`kscreen-doctor` output is colour-coded even into a pipe**, so `^Output`
  matches nothing until the codes are stripped.
- **Output ids renumber** when an output appears or goes. Read them fresh
  every call; a hardcoded id once enabled a monitor instead of the virtual
  output and left a custom mode on a real display.
- **Resolving a Bonjour service yields an interface-scoped IPv4 address** on
  a plain LAN — `192.168.50.33%en1`. Left on, reqwest reads it as an invalid
  international domain name and every host on the network reads as offline.
- **The first pairing request waits on a person, not a network.**
  `getservercert` does not return until the PIN is entered, so a per-request
  timeout applies to someone walking to another machine. Twenty seconds was
  not enough and read as an unreachable host; the run that worked took 38
  seconds. It uses `peer::PAIR_TIMEOUT` now, shared so the two halves cannot
  drift.
- **`.local` names cost ~305ms per probe** against 0–1ms for an address, so
  resolve once and probe the address. Five hosts by name is 1.5s a sweep.
- **Sunshine enumerates displays when a stream starts**, not when the service
  starts, so pinning it to an output cannot be checked without a client
  connecting.
- **Anything behind `cfg(target_os = "linux")` is only checked by CI.** A Mac
  compiles none of it, and with `-D warnings` dead code is an error — two
  functions that composition had made unreachable passed every local check
  and failed on Ubuntu alone. There is no `scripts/check-linux.sh` to match
  `check-windows.sh`, and no cheap way to write one.
