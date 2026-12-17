# Dusk on iOS

A client, never a host. iOS cannot capture other apps' screens, so a phone or
iPad can only ever connect to one of your machines — the device grid shows
your hosts and this device is not one of them.

## What is here

| | |
|---|---|
| `DuskKit/` | The Swift side: `Dusk` (an actor over the C ABI) and `HostBrowser` (Bonjour discovery) |
| `../src-tauri/ffi/` | `dusk-ffi`, the C ABI over `dusk-core` |
| `../src-tauri/core/` | `dusk-core`, the platform-independent half — host records, pairing, GameStream queries |

What an iOS client can do today: mint its own identity, find hosts on the
network, and ask one whether it is up, busy, and paired with this client.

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
- **Pairing from the phone.** `dusk-core` has the whole connecting side
  (`cert_pairing::accept_reply`, `peer::ask_cert`), but `dusk-ffi` does not
  expose it yet. Recording the result is this client's own job — there is no
  moonlight-qt store to write to.
- **The device grid.** SwiftUI, rebuilt rather than shared with the React
  desktop UI.
- **EC vs RSA client certificates.** `generate` mints EC (P-256), which is
  rcgen's default and what rustls negotiates happily. Sunshine's watchdog
  already handshakes with an EC certificate, so this is very likely fine —
  but no *paired* EC identity has been tested against a real host yet. Worth
  checking before building much on top of it.

## Distribution

Unresolved, and does not block anything. Embedding moonlight-common-c means
shipping GPLv3 under Apple's App Store terms, which the FSF reads as
incompatible — the old VLC fight. AltStore sidesteps it; TestFlight defers
the question entirely and is the right first move.
