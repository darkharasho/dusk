# Dusk on iOS

A client, never a host. iOS cannot capture other apps' screens, so a phone or
iPad can only ever connect to one of your machines — the device grid shows
your hosts and this device is not one of them.

## What is here

| | |
|---|---|
| `DuskKit/` | The Swift side: `Dusk` (an actor over the C ABI), `HostBrowser` (Bonjour), `IdentityStore` (Keychain), `HostRegistry` (what the grid binds to) |
| `../src-tauri/ffi/` | `dusk-ffi`, the C ABI over `dusk-core` |
| `../src-tauri/core/` | `dusk-core`, the platform-independent half — host records, pairing, GameStream queries |

What an iOS client can do today: mint and keep its own identity, find hosts
on the network, and ask each whether it is up, busy, and paired with this
client — folding two addresses for one machine onto one card.

Verified against real hardware (a Mac mini and a Bazzite box, both running
Sunshine): Bonjour finds both, each resolves and probes in ~2s, and a
certificate paired with Bazzite reads back as `paired` with the app it is
running.

## Building

```sh
# The Rust library, for this Mac — needed before `swift build`/`swift test`.
cd ../src-tauri && cargo build -p dusk-ffi --release

# The Swift package, and its tests against the real bridge.
cd ../ios/DuskKit && swift build && swift test

# Against a real Sunshine host on your network:
DUSK_TEST_HOST=192.168.1.50 swift test
```

For an actual app, build the XCFramework and link that instead:

```sh
../src-tauri/ffi/build-xcframework.sh     # → ffi/build/DuskFFI.xcframework
```

`Package.swift` links the macOS static library with `unsafeFlags`, which is
deliberately local-only — a package using `unsafeFlags` cannot be depended on
as a versioned product. That is the right constraint: this is how the bridge
is *tested*, not how an app ships. An Xcode app target links the XCFramework
and drops the `CDuskFFI` shim for the framework's own module.

## Decisions already made, and why

**Bonjour, not the Rust `discovery` module.** The desktop browses mDNS with
`mdns-sd`, which opens raw multicast sockets; on iOS that needs
`com.apple.developer.networking.multicast`, an entitlement Apple grants by
application and review. `NWBrowser` needs no entitlement and finds the same
hosts, because Sunshine advertises an ordinary Bonjour service. The service
type `_nvstream._tcp` is shared with the Rust side and nothing else is.

**JSON across the C ABI, not a modelled one.** Everything core returns
already derives `Serialize`, so restating each type in C and keeping the two
in step buys nothing. One string type crosses; Swift decodes it with the
`Codable` conformance it was going to write anyway.

**Blocking calls, not callbacks.** `dusk-ffi` owns a tokio runtime and every
call blocks. `Dusk` is an actor, so the `await` at each call site makes it
visible that a probe is not main-thread work.

**This device mints its own identity.** There is no moonlight-qt to borrow
one from, so `ClientIdentity::generate` makes one. `moonlight/identity.rs`
always said ownership would flip at the embedded-client swap; on iOS it is
flipped from the start. **Mint once and keep it** — the Keychain, not
`UserDefaults`. A second identity is a second client to every host and has to
pair again.

## Not done yet

- **The stream.** The plan is to fork moonlight-ios and reskin it rather than
  embed moonlight-common-c: the fork already has VideoToolbox decode,
  GameController input, touch controls and an overlay. This is the bulk of
  the remaining work.
- **Pairing from the phone — and it is blocked.** Nothing in Dusk implements
  Sunshine's own `/pair` handshake: `Moonlight::pair` shells out to
  moonlight-qt, which gets it from moonlight-common-c. Dusk's `cert_pairing`
  is the *account* half (two Dusks vouching for each other), which rides on
  top of a pairing that already happened. So iOS can only pair once either
  the moonlight-ios fork exists, or the GameStream pairing handshake is
  implemented in `dusk-core` directly. See "What to decide next".
- **The device grid.** SwiftUI, rebuilt rather than shared with the React
  desktop UI.
- **A *paired* EC certificate.** `generate` mints EC (P-256). Confirmed
  against both real hosts that Sunshine completes the TLS handshake with it
  and answers at the application level (`authenticated: true`, `notPaired`),
  so the handshake is not a risk. What is still untested is whether Sunshine
  stores and later matches an EC certificate *after* pairing — which cannot
  be checked without pairing, and pairing can restart Sunshine mid-stream.

## Distribution

Unresolved, and does not block anything. Embedding moonlight-common-c means
shipping GPLv3 under Apple's App Store terms, which the FSF reads as
incompatible — the old VLC fight. AltStore sidesteps it; TestFlight defers
the question entirely and is the right first move.

## What to decide next

Pairing on iOS needs one of two things, and it is the only real fork left:

**Fork moonlight-ios.** Pairing and streaming arrive together, because the
fork already has moonlight-common-c. Least work, and the streaming client is
needed regardless. The cost is that pairing then lives in Objective-C inside
the fork rather than in `dusk-core`, so the desktop and the phone pair by
different code.

**Implement GameStream pairing in `dusk-core`.** The handshake is documented
and about 300-400 lines: salt plus PIN into an AES key, a client challenge, a
server challenge response, a pairing secret, and a signature check against
the server certificate. It would give both platforms one pairing path, make
`cert_pairing`'s no-PIN route work on iOS, and eventually let the desktop stop
shelling out to moonlight-qt to pair at all. More work, and it is crypto, so
it wants care and a real host to verify against — both of which are available.

Worth noting this is not "reimplementing the streaming protocol", which is out
of scope: it is the client side of Sunshine's *existing* pairing, which the
project already says it accepts rather than reinvents.
