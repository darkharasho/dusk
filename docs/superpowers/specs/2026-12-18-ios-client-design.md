# Dusk on a phone or tablet

Date: 2026-12-18. Status: partly built. The core, the bridge, pairing to and
from Swift, and the Wayland host side are done and proved on hardware. The
grid, the stream and touch input are not.

## Why

Dusk's grid is "my machines", and the machine most often in someone's hand is
not in it. A phone or tablet cannot host — iOS will not let an app capture
another app's screen — so it joins the grid as a client and nothing else.

The brief is **remote desktop before gaming**, and that ordering decides
everything below. A desktop that does not fill the panel is the feature
missing rather than a rough edge, so a stream the shape of the device matters
more than frame pacing does. An iPad is 1.43:1 against an ultrawide's 2.39:1;
without something done about that, a tablet gets a thin letterboxed strip.

Most of what a client needs already exists and is now platform-independent.
`dusk-core` holds the host records, the GameStream queries, the Dusk-to-Dusk
protocol and — since this work — Sunshine's own pairing handshake. It builds
for `aarch64-apple-ios` untouched, because choosing rustls over the platform
TLS stack had already paid for it.

## Goals

- Every machine on the network appears as a card: online, paired, and
  idle or busy. One card per machine, not per address.
- The device pairs with a host **from the phone**, with no desktop involved
  and no moonlight-qt anywhere.
- A stream arrives the shape of the device's panel, edge to edge, when the
  host is able to give it one.
- The identity survives reinstalling nothing and relaunching everything: mint
  once, keep it in the Keychain, pair once per host.
- Hosts found by Bonjour, and by hand for anything multicast cannot reach.
- The whole of it works against an unmodified Sunshine.

## Non-goals

- **Hosting from the device.** Not a scoping decision; iOS cannot do it.
- **An embedded renderer written here.** The stream comes from a fork of
  moonlight-ios, which already has VideoToolbox decode, GameController input,
  touch controls and an overlay.
- **Sharing the device grid's UI with the desktop.** The React grid stays
  where it is; the phone gets SwiftUI over `HostRegistry`.
- **The no-PIN account path, in this step.** `cert_pairing` needs the account
  machinery, which is still Tauri-coupled in the app crate. PIN pairing first.
- **Game-shaped input.** Controllers come free with the fork; a trackpad-style
  pointer and text entry are the work, and they come after a stream exists.
- **Deciding distribution.** TestFlight defers it; nothing here is blocked on
  App Store versus AltStore.

## Anti-goals

- **Minting a second identity.** A new certificate is a new client to every
  host and silently loses every pairing. Anything that mints must read first,
  and the ephemeral store must never be a fallback the app reaches by
  accident.
- **Two cards for one machine.** A host on Wi-Fi and a VPN advertises twice.
  Sunshine's `uniqueid` is what collapses them.
- **Claiming a machine is paired when it cannot be reached.** Pairing and
  activity go to unknown the moment a probe fails, rather than sitting there
  stale and confident.
- **A private key anywhere but the Keychain.** Not `UserDefaults`, not a file,
  never in a log or a `Debug` output.
- **Telling someone their host can size a stream when it cannot.** A Mac host
  cannot, and saying otherwise sends them hunting a setting that will not help.
- **Naming Sunshine or Moonlight in the UI** (project rule).

## How it fits together

**Three layers, and the boundary is the C ABI.**

```
SwiftUI views
   │
DuskKit — Dusk (actor), HostBrowser, IdentityStore, HostRegistry
   │  JSON over a C ABI, blocking calls
dusk-ffi — one tokio runtime, owns no policy
   │
dusk-core — host records, GameStream queries, peer protocol, pairing, TLS
```

**Discovery is Bonjour, not the Rust `discovery` module.** `mdns-sd` opens raw
multicast sockets, which on iOS needs
`com.apple.developer.networking.multicast` — an entitlement Apple grants by
application and review. `NWBrowser` needs none and finds the same hosts,
because Sunshine advertises an ordinary Bonjour service. Only the service type
`_nvstream._tcp` is shared between the two implementations.

A browse result is resolved to an **address** before anything is probed.
Measured: a `.local` name costs ~305 ms per probe against 0–1 ms for an
address, so five hosts by name is 1.5 s a sweep.

**The device owns its identity.** There is no moonlight-qt store to borrow
from, so `ClientIdentity::generate` mints one — P-256, which Sunshine stores
and matches, measured against a real host. Alongside it the device needs a
stable `uniqueid`, because Sunshine keys its paired-client list on that and it
must be the same on every later request. Both are minted together, stored
together, and read before anything mints.

**Pairing is Sunshine's own handshake, run from core.** Six requests: the
certificate exchange, a client challenge, the host's challenge answered, the
signature check, the client's pairing secret, and a TLS confirmation. The PIN
never travels — it is mixed into an AES key on both ends.

The client picks the PIN and shows it; the person types it on the host. So the
call blocks until that happens, which means **the UI has to be up before the
call is made**, not after it returns.

**The host decides whether a stream can be the device's shape.** No client
work reaches this. `dusk_host_screen` asks the host's Dusk what it will stream
at for a given panel, and the host answers with the nearest it can manage.

## Behaviour

- First launch mints an identity and a unique id, and stores them. Every later
  launch reads them.
- The grid starts empty and says it is looking, rather than saying there are
  no machines.
- A host that has never been paired shows as not paired and offers to pair. A
  host answering over plain HTTP shows pairing as *unknown*, because Sunshine
  tells everyone the same thing there.
- Pairing shows a four-digit PIN and waits. A wrong PIN is reported as a wrong
  PIN and offers a retry; everything else is reported in the host's own words.
- A machine that stops answering goes offline and its pairing and activity go
  to unknown.
- Two addresses for one machine collapse to the faster one, because that is
  the one worth streaming over.

## What the host has to be able to do

Measured, and worth stating because it is the part no client change reaches:

| Host | A stream the shape of a phone or tablet? |
|---|---|
| Windows + virtual display driver | Yes, to any mode in `virtual_screen::MODES` |
| Linux on Wayland | Yes, via `vkms` + `kscreen-doctor` |
| Linux on X11 | Yes, to any size — it scales the framebuffer |
| macOS | **No** |

And only when `virtual_screen` is on. With it off the host answers with its own
monitor and ignores what the client asked.

**The Mac row is a product problem, not a technical one.** Anyone whose only
host is a Mac gets nothing from the headline feature. Either the client grows
a fallback — fit, pan or crop on the device — or the app says plainly that
this host cannot, and does not pretend a setting would fix it. Deciding which
is out of scope here and should not be left to whoever builds the grid.

## Left to the builder

- Whether the paired-host list lives in the Keychain beside the identity or in
  a plain store beside it. The certificates are not secret; the private key is.
- Whether `HostRegistry` keeps probing in the background, and what it does
  about iOS suspending it.
- How a PIN is shown — a sheet, a card on the device's tile — and how a
  pairing in flight is cancelled.
- The shape of the manual-address entry, which is a peer of discovery rather
  than a fallback, since multicast rarely survives a VPN hop.
- Whether `dusk-ffi` grows a callback form later. Everything is blocking today
  and an actor hides it; a long pairing is the first call where that might not
  be enough.
- Tests. At minimum: the identity is minted once and only once, a wrong PIN is
  distinguishable from an unreachable host, two addresses for one machine
  collapse, and a reply shape core might rename decodes to something rather
  than throwing.
