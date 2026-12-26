# Dusk on iOS

A client, never a host. iOS cannot capture other apps' screens, so a phone or
iPad can only ever connect to one of your machines — the device grid shows
your hosts and this device is not one of them.

## What is here

| | |
|---|---|
| `DuskKit/` | The Swift side: `Dusk` (an actor over the C ABI), `HostBrowser` (Bonjour), `IdentityStore` and `AccountStore` (Keychain), `Account` (the sign-in), `HostRegistry` (what the grid binds to) |
| `App/` | The Capacitor shell. `DuskPlugin.swift` forwards the page's calls onto DuskKit and nothing more |
| `../src-tauri/ffi/` | `dusk-ffi`, the C ABI over `dusk-core` |
| `../src-tauri/core/` | `dusk-core`, the platform-independent half — host records, pairing, GameStream queries |

What an iOS client can do today: mint and keep its own identity, find hosts
on the network, ask each whether it is up, busy and paired, fold two
addresses for one machine onto one card, **pair with a host from the
device** — showing a PIN that is typed on the host, with no desktop involved
— and **sign in with GitHub so your own machines pair with no PIN at all**,
which is the desktop's scheme unchanged on the wire.

Verified against real hardware (a Mac mini and a Bazzite box, both running
Sunshine): Bonjour finds both, each resolves and probes in ~2s, and a
certificate paired with Bazzite reads back as `paired` with the app it is
running.

## Building

The GitHub OAuth client ID is baked into `dusk-core` at build time and is
public by design — the device flow has no secret. CI sets
`DUSK_GITHUB_CLIENT_ID` from a repository variable; a local build can keep it
in the repo's untracked `.env`. With none, the app says sign-in is
unavailable in this build rather than failing somewhere obscure.

```sh
# The Rust library, for this Mac — needed before `swift build`/`swift test`.
cd ../src-tauri && cargo build -p dusk-ffi --release

# The Swift package, and its tests against the real bridge.
cd ../ios/DuskKit && swift build && swift test

# Against a real Sunshine host on your network:
DUSK_TEST_HOST=192.168.1.50 swift test

# Pair with one. Prints a PIN to type on that host, and waits.
DUSK_PAIR_HOST=192.168.1.50 swift test --filter pairsWithARealHost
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

- **A real-device pass on the Keychain.** `swift test` runs in an unsigned
  test bundle, which has no data-protection keychain to reach: the test that
  checks the sign-in is stored `WhenUnlockedThisDeviceOnly` says so and skips
  (`OSStatus -34018`). In the app, signed even to run locally, it works.
- **The stream.** The plan is to fork moonlight-ios and reskin it rather than
  embed moonlight-common-c: the fork already has VideoToolbox decode,
  GameController input, touch controls and an overlay. This is the bulk of
  the remaining work.

## Distribution

Unresolved, and does not block anything. Embedding moonlight-common-c means
shipping GPLv3 under Apple's App Store terms, which the FSF reads as
incompatible — the old VLC fight. AltStore sidesteps it; TestFlight defers
the question entirely and is the right first move.

## Filling the device's screen

For remote desktop rather than gaming, this is the thing that matters, and
Dusk already has the mechanism: `dusk_host_screen` asks a host what size it
will stream at *for a screen this size*, and the host answers with the
closest size its display can manage. `DeviceScreen.nativePixels` supplies the
panel's real pixels — `UIScreen.bounds` is points, and telling a host 393×852
would get a stream scaled to a tenth of an iPhone's panel.

It asks the **Dusk** on the host, not Sunshine, so a host without Dusk
cannot answer.

### Whether the host can actually do it

Measured rather than assumed, and this is the real constraint — it is a
*host* capability, not something the client can fix:

| Host | Can size a stream to a phone or tablet? |
|---|---|
| Windows + virtual display driver | Yes, to any mode in `virtual_screen::MODES` |
| Linux on X11 | Yes, to **any** size — it scales the framebuffer rather than driving the panel |
| Linux on Wayland | **No.** `screen_mode::offer_for` returns `None` before `xrandr` is asked |
| macOS | **No.** `enable` answers "This machine cannot give a stream a screen of its own size." |

And in every case it only happens when `virtual_screen` is switched on; with
it off `peer::display_answer` returns the host's own monitor and ignores what
the client asked. Both test machines answered 3440×1440 — the monitor — to an
iPhone's 2.17:1 and an iPad's 1.43:1 alike.

`MODES` now lists the current iPad and iPhone panels. Before that, the
closest mode for an 11-inch iPad was 2256×1504 — 3:2 against its 1.43 — so
every tablet streamed with bars, which is the whole feature missing. A
Windows host that already had the setting on keeps its old list until the
setting is turned off and on again, because the driver only rereads it when
its device restarts.
