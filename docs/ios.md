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

- **The stream, as far as a picture.** Tapping a paired, online card opens
  that machine's desktop full screen, and video has arrived from a Windows
  host and from a Linux one. What that first run found is three sections
  below: no pointer at all from an iPad's trackpad, green padding down two
  edges of an AMD host's HEVC, and a picture running under the display's
  rounded corners. All three are answered here; none of the answers has been
  back in front of a real host yet.

## The stream, as built

The documented plan was "fork moonlight-ios and reskin it". What was done is
narrower and, in the end, less of somebody else's code to carry: the protocol
is taken whole, the decoder and the keycode table are taken and trimmed, and
everything a desktop client needs that a game client does not is Dusk's.

### What came from where

`ios/vendor/NOTICE.md` is the authority and lists every change with its
reason. In outline:

| | |
|---|---|
| `moonlight-common-c` | A submodule at `b9260364`, unmodified. The protocol, with enet and nanors. |
| `moonlight-ios` | Six files copied from `e4ba712`, under their own names. VideoToolbox decode, the connection, the keycode table. |
| libopus, libcrypto | Upstream's prebuilt ones, fetched by `scripts/fetch-ios-deps.sh` against a pinned tag and a checked digest. Not in the repository. |

Three of upstream's dependencies are **not** here, and dropping each was a
measured saving rather than a preference:

- **SDL3** opened an audio device and did nothing else. `DuskAudioRenderer`
  does it with AudioQueue, which is on the device already. That is a 30 MB
  embedded framework not shipped.
- **FFmpeg** built an `av1C` configuration box, for a codec Dusk never offers
  the host. Three static libraries, one unreachable branch.
- **expat** is included by exactly one file of moonlight-common-c,
  `Pairing.c`, which Dusk does not compile — pairing happens in `dusk-core`
  with this device's Keychain identity.

### What the session does

1. Ask the host what size it will stream at for a screen this size
   (`dusk_host_screen`), passing the real pixels of the area the picture may
   actually use — the stream view minus the rounded corners — rounded to a
   size an encoder will not pad. See "The rounded corners eat the desktop's
   own" and the codec paragraph below.
2. `GET /launch` — or `/resume`, if the host says it is already streaming —
   over TLS, as this device's stored identity, against the host's pinned
   certificate. In `dusk_core::launch`, so the query string and the reply
   both have ordinary Rust tests.
3. Hand the RTSP session URL, the `appversion` and the session's input key to
   `LiStartConnection`.
4. On the way out: let go of anything held and stop the connection, then
   `GET /cancel`, because leaving on purpose ends the session — see
   "Leaving on purpose ends the session".

The Desktop app's id is read from the host's own app list, because Sunshine
numbers it differently on every machine.

The view is presented over `MainViewController`, which covers the brand
strip as well as the page — `MastheadView` is a subview of the web view, so
a full-screen presentation takes both. If the strip ever moves to the
window, the stream has to hide it by hand.

A card that is mid-pairing does not open, either way round: a host
restarting to load a pairing it has just taken will refuse a stream, and a
quiet pairing in flight is seconds from changing the answer. Opening either
would be a failure screen for something that was about to work on its own.

**HEVC and H.264 are both offered** and the host picks, so the fallback costs
no retry — *unless* the answer is a size an encoder is known to pad. Measured
on a Linux host with an AMD card: Mesa's HEVC encoder works in blocks of
64x16 and sends the padding, so a picture whose width is not a multiple of 64
or whose height is not a multiple of 16 arrives with a green band down the
right edge and along the bottom. H.264 on the same card is clean at any size.

Two halves answer it, both in `DuskKit`:

- **Ask for a size nobody has to pad.** `EncoderSize.aligned` takes the
  picture area in real pixels and returns the nearest aligned size that is no
  larger, losing no more than a tenth of either edge *or* of the area, and
  among what is left taking the closest aspect ratio. The area bound is not
  decoration: without it, 2388x1668 comes back 2176x1520 — 9% narrower — to
  save eight pixels of bar, and softer text is what somebody sees.
- **Offer H.264 alone when the answer is unaligned anyway.**
  `StreamSettings.formats` keeps both codecs for an aligned size, and for a
  host that said it runs Windows or macOS, where the bug is not. Everything
  else, including the 1920x1080 fallback that is used when nothing answered,
  gets H.264. Above 4096 either way HEVC stays whatever the alignment says: a
  stream H.264 cannot carry is not a fallback.

Not 10-bit and not 4:4:4: HDR on somebody's desktop buys nothing,
and 4:4:4 doubles the bitrate for text that is already legible. 60 fps. The
bitrate follows moonlight-qt's measured anchors by pixel count — 1080p60 at
20 Mbps — with a floor of 5 Mbps, because this is for *reading* a desktop and
a desktop at 2 Mbps is unreadable text, and a ceiling of 15 Mbps on anything
that looks remote.

### Touch as a desktop input

A desktop being read is not a game, and `DuskKit.Trackpad` is where that
stops being a slogan. One finger moves the pointer like a trackpad; a tap is
a left click; two fingers tapping together are a right click; two fingers
dragging scroll; hold-then-drag drags; a pinch zooms **this device's** view
and the host never hears about it.

Modelled on moonlight-ios's `RelativeTouchHandler`, which had reached the
same conclusions, but rewritten as a value type with no UIKit in it so the
rules can be tested rather than only tried. Two of them are worth stating
because they are not obvious:

- **The peak finger count decides, not the final one.** Two fingers never
  leave the glass at the same instant, so a right click read from the count
  at lift-off is a left click about half the time.
- **Travel below one host pixel accumulates.** Scaled down — a large view
  onto a small host — a slow drag moves a fraction of a pixel per callback,
  and discarding each of those means the pointer never moves at all. The
  first version of this had a `defer` that overwrote the anchor being kept
  on purpose, and the test for it is the only reason it was found.

### A trackpad or a mouse, which is not a finger

An iPad with a Magic Keyboard is the other half, and none of the rules above
apply to it. Three things differ and all three follow from a pointer having a
position on the glass where a finger has none:

- It sends an **absolute** position — `LiSendMousePositionEvent` against the
  picture rect, clamped to it, with the picture's own size as the reference
  so the library scales onto the host itself. Hovering counts, which is most
  of what using a desktop is. It is right while pinch-zoomed with nothing
  extra: the zoom is a `transform` on the view, and a touch's location comes
  back through it already.
- Its **buttons go down and up when they do**, read from `UIEvent.buttonMask`
  — primary, secondary, and button 3 for the wheel click. Nothing waits 650
  ms and nothing cares whether it travelled 5 points, which is what makes
  click-and-drag select text rather than nothing.
- **Scrolling** is a `UIPanGestureRecognizer` restricted to scroll events —
  `allowedScrollTypesMask` and `maximumNumberOfTouches` of zero, so it can
  never be a second reading of a finger — and it carries both axes.

The iPadOS pointer is hidden over the picture with a `UIPointerInteraction`,
because the host draws one in the picture and two a few pixels apart is worse
than either alone. The Dusk controls are a sibling view and keep theirs.

None of it arrives at all without `UIApplicationSupportsIndirectInputEvents`
in `Info.plist`: iPadOS otherwise translates a trackpad into taps, which is
why a click did something slightly wrong and a hover did nothing.

### Was a finger ever reaching the host?

Asked because "the mouse does not work" could as easily have been
hit-testing, the controls overlay, or the presentation. It was not: a
`#if DEBUG` recorder in the preview path logs every `PointerInput` the view
produces, and `AppUITests/StreamInputUITests` drives a real drag and a real
tap at it on both a phone and a tablet. A drag is relative moves, a tap is a
left click, and nothing a finger does sends an absolute position.

## What has not been proved

Said plainly, because everything above reads as though it works:

- **The three fixes from the first real run have not been back to a host.**
  Video decoded from a Windows host and from a Linux one, which is what
  found them; the pointer work, the encoder alignment and the corner
  clearance since are simulator and unit tests only. In particular nothing
  has confirmed that an aligned size actually removes the green band, or
  that `LiSendHighResHScrollEvent`'s sign is the one a desktop expects.
- **The waiting-out of a sleeping Mac has only been reasoned about.** The
  sequence it answers was traced on a real host; the answer has not been
  back in front of one. In particular nothing has confirmed that 150
  seconds is enough, or that `hostScreen` before every try really does keep
  the display from going back to sleep.
- **No cancel has been proved to arrive.** The reply parsing has tests, the
  retrying and the background task do not — nothing here has watched a
  Windows host go back to `SERVER_FREE`, and nothing has watched the
  20-second rule fire on a real device.
- **Nothing has heard a sound from this code.** The interruption handling
  and the logging are reasoned fixes to paths a simulator will not take.
- **Whether the audio start was ever the cause is unknown; no sound as
  well as no pointer makes it the leading reading, and the simulator
  measurements still lean against it.** On a simulator the calls that used to be
  in front of the input stream cost 0.2 ms. It could block in principle, it
  no longer can, and that is the whole of the claim. The Details panel is
  there so the next session answers the question rather than another
  reading of the source.
- **Nothing has run `LiStartConnection` outside a real host.** The stage
  order — control, video, audio, input — and the claim that `LiSend…`
  answers -2 until the last of them is upstream's code read and, for the
  -2, confirmed by a unit test with no connection. It is not confirmed
  end to end.
- **No hardware pointer has been tried.** The simulator has no indirect
  pointer to give, so every `UITouch.type == .indirectPointer` path — the
  button mask, the hover, the scroll recognizer — is written and unexercised.
- **The audio path has never played a sample.** `DuskAudioRenderer` replaced
  SDL, which is the largest single departure from upstream, and it is
  unexercised.
- **The pinned-certificate TLS client has never completed a handshake.**
  `tls::tls_client_pinned` has the shape of the one beside it and no test
  that runs it against a host.
- **Coming back from the background has never resumed a real session.** The
  `/resume` path is the one the host takes when it says it is busy, and
  nothing here has made a host say that.

## What is left

### An iPad will not go landscape

Measured, and it is the system's rule rather than a bug to fix: iPadOS
ignores an interface-orientation request from any app that supports
multitasking, and iPadOS 26 — where every app is in a resizable window —
ignores `UIRequiresFullScreen` as well. An iPad Pro 13-inch opens a desktop
in a 1032x1376 portrait view with that key set and without it.

So the stream asks the host for a picture the shape of **the view it really
has** rather than the panel's landscape size. A portrait desktop that fills
an iPad beats a landscape one squashed into it. Whether that is the right
answer, or whether a tablet should rotate its own picture inside a portrait
window, is open.

### The black bars were a flag nobody set

A Windows host logged `"Optimize game settings" is not set in the client!
Resolution will not be changed`, left its virtual display at 800x600, and
padded that into the stream. GameStream calls the flag "optimize game
settings" and a game client reads it that way, which is why Dusk sent 0 with
a comment about not changing resolution twice. Sunshine does not read it
that way: `sops` is the flag it checks before it will **resize the display it
is capturing**, which is the whole of what this client wants from a host. It
is sent as 1 now.

### Leaving on purpose ends the session

The failure, in full, because none of it is obvious from the phone: a phone
opened a desktop on a Windows host, streamed, and left. The host kept the
session — `SERVER_BUSY` — and *because the session was still open* Sunshine
never restored the displays it had changed for it. The machine's real
monitor stayed off, leaving only the virtual screen. This is not a tidiness
problem.

The desktop settled the rule at v0.3.75 and the phone matches it:

- **Leaving on purpose ends the session.** Disconnect, Close on a failure,
  Cancel while it is connecting — if a launch has gone out that the host
  may have acted on, going back to the grid sends `/cancel`. One way out,
  one outcome, and no second button beside it.
- **A connection that drops keeps it.** A drop does not leave this screen
  on its own, so what it leaves behind is still there for **Try again** to
  rejoin — which is the whole reason resuming exists.

`DuskKit.SessionGrace` holds the two things that are not obvious from
either sentence: that a launch counts from the moment it is *sent* rather
than when it answers — the macOS hang is a reply that never comes, and one
pointless `/cancel` is far cheaper than a monitor left off — and how long
the app may be away before the grace runs out.

### Making a cancel actually arrive

It used to be a detached task with `try?` in front of it, started as the
screen was dismissed. Every part of that was wrong:

- **It was dropped on the way out.** Nothing held the app awake, so a
  cancel begun as the app was backgrounded never finished. There is a
  `UIBackgroundTask` around it now.
- **One attempt.** A cancel that arrives while the host is still tearing
  the stream down is refused. Three tries, 1.5 seconds apart.
- **Nobody read the answer.** `dusk_core::launch::cancel` discarded the
  reply; it reads `status_code` *and* `<cancel>` now, because a host that
  took the request and closed nothing answers 200 with `<cancel>0</cancel>`.
- **It could overtake the client's own shutdown.** `Connection.terminate`
  dispatches `LiStopConnection()` to another queue and returns, so a cancel
  sent the instant the view was dismissed reached a host that still had a
  client attached. The vendored `terminateThen:` says when the stop has
  really happened, and the cancel waits for it — up to three seconds.

**Going away** keeps today's quick rejoin for a short absence: the session
staying open is what makes coming straight back a resume rather than a
relaunch. Past `SessionGrace.patience` — 20 seconds — or the moment iOS says
the background time is nearly up, the session is closed instead. iOS gives roughly 30 seconds, so the decision has to be well
inside it. Coming back after that starts a fresh session, which is right:
there is nothing over there to resume. `applicationWillTerminate` makes a
blocking best effort, because a detached task started there dies with the
process.

A host that ends the session itself is the one case that sends no cancel:
a graceful termination that reaches the current attempt is the host
closing it, and asking anyway earns a refusal and a notice about something
that is already gone. This device's *own* stop cannot be mistaken for it —
tearing the connection down bumps `attempt` first, so the graceful code it
produces is dropped.

If a cancel ultimately fails the stream screen is long gone, so the grid is
told: one sentence naming the machine, saying it may still have a session
open and what to do about it.

### A bitrate decided by one TLS handshake

Both hosts in the first real run sat on the same Wi-Fi as the device and both
were capped at the remote ceiling of 15 Mbps, because `Network.seen` called
anything over 15 ms remote. That number was never a round trip: `rttMs` times
a whole HTTPS request — TCP connect, a fresh TLS handshake with a client
certificate, a request, an answer — over Wi-Fi against a host that is also
busy. Fifteen milliseconds is roughly the cost of doing that at all on a
LAN.

`DuskKit.HostAddress` reads the address instead, which says what it says:

| | |
|---|---|
| RFC 1918, link-local, unique local, loopback, a `.local` name | this network |
| 100.64.0.0/10, and `fd7a:115c:a1e0::/48` | a tunnel — both are what a tailnet hands out |
| anything else, including a name that is not `.local` | elsewhere |

The Tailscale prefix is checked **before** unique-local, which it is inside;
checking the other way round calls every tailnet address a LAN and asks a
tunnel for 80 Mbps. Latency survives only as a backstop: a host on this
network that takes more than 150 ms is not on a link that will carry it
either.

### A picture, and no input at all

Twelve seconds of video from the Windows host and not one input event in its
log after its own nudge at session start, while the Linux host took relative
moves. Hover-only use of an iPad trackpad would explain it and is not proved.
What *is* established is a second candidate, and it was worth closing
whatever the cause:

moonlight-common-c starts its streams in order — video, then audio, then
input — and the audio one is started by calling `ArInit` synchronously on the
connection's thread. `ArInit` called `AVAudioSession`'s `setCategory:` and
`setActive:`, both of which cross to another process, and then opened an
AudioQueue. A slow one of those delays the **input** stream, and until that
is up every `LiSend…` returns -2 — a session with a picture and no input,
which is exactly the shape seen. All of it is off that thread now and
`ArInit` returns at once; the sound simply starts a fraction of a second
later, which `playSamples:count:` already coped with.

Then it happened again with a **finger**, on a real device: neither
tapping nor dragging did anything. That rules the pointer work out as the
cause, and leaves the stretch from `PointerInput` to the wire.

And then one more fact that changes the odds: **there was no sound
either**, and both hosts' logs show the host *did* start its audio
encoder. A picture with no sound and no pointer is the exact shape of
`ArInit` never returning — the library starts control, video, audio, then
input, so a stuck audio start leaves the picture running, the sound
missing, and every `LiSend…` answering -2.

It is still a hypothesis. The other reading is that `LiStartConnection`
stalls somewhere else after video, which would look identical from the
device. So the point of the work below is to make one screenshot separate
them.

#### What is measured

`ios/App/AppTests` is a unit-test bundle loaded *into* the app, so it can
call the vendored callbacks and time them. On an iPhone 17 Pro simulator:

| | |
|---|---|
| `ArInit` on the connection's own `NSOperation` thread | **0.0–0.1 ms** |
| …with a `WKWebView` alive | **0.0 ms** |
| …with another audio graph playing | **0.7–1.0 ms** |
| …with the main thread in a busy loop | **0.0 ms** |
| …worst of ten start/stop cycles | **0.0 ms** |
| `ArCleanup` straight after it | **0.0–0.2 ms**, worst over ten cycles **20–82 ms** |
| The device actually open, after `ArInit` returned | **~10 ms later** |
| `setCategory:` + `setActive:` synchronously | **0.2 ms** |
| 1000 `LiSend…` with no connection, from the main thread | **0.42 ms** |

**That last-but-one row is the honest answer about the audio theory: on a
simulator, the calls that used to be in front of the input stream cost two
tenths of a millisecond.** The theory is not supported by anything
measurable here. A simulator's `AVAudioSession` is a shim over the Mac's
CoreAudio and a device's is a trip to `mediaserverd`, so this is not a
refutation either — it is an absence of evidence, and it is why the fix
below is defence rather than a cure.

What the harness is *not*: a fake host. Reaching the input stage for real
means answering the RTSP handshake and standing up an encrypted ENet
control stream, which is a second implementation of the protocol to be
wrong in its own way. The stage order itself is upstream's and unchecked
here.

#### What changed anyway

`ArInit` cannot block. The `AVAudioSession` calls and the `AudioQueue` open
happen on a serial queue of the renderer's own, with a generation check
between each step so a `stop` arriving mid-open is waited on for one call
rather than all of them. `ArCleanup` bumps the generation first and then
drains the queue — never while holding the lock, and never from the queue
itself, which is checked with a `dispatch_specific` rather than remembered.
Samples arriving before the device is open are dropped: 200 of them take
0.0 ms.

#### Video on the main thread

`displayLinkCallback` drains `LiPollNextVideoFrame` on the main run loop,
and `DrSubmitDecodeUnit` mallocs and memcpys each frame. Reasoned rather
than measured, because it needs a host: at 2852x2006 and 60 fps the
bitrate curve asks for ~55 Mbps, which is ~115 KB an average frame. A
memcpy of that is single-digit microseconds, the `CMBlockBuffer` work is
the same order, and the decode itself is asynchronous inside
`AVSampleBufferDisplayLayer`. Frame pacing is off, so the drain loop
normally runs once a tick. Even a ten-frame burst is about a millisecond —
far short of what it takes to delay a touch, which UIKit delivers on the
same run loop a touch arrives on. **Not proved. Reasoned, with numbers.**

The other half of that question *is* settled: sending from a touch
callback cannot block for long. With no connection `LiSendMouseMoveEvent`
answers -2 before taking a lock at all — 1000 of them in 0.42 ms — and
with one it takes `batchedInputMutex`, which the input thread holds only
to build and encrypt one small packet. One thing did need fixing: a
synthetic click held a *global-pool* thread for its 100 ms hold, so a
flurry of taps asked the system for a flurry of threads. Clicks now run on
one serial queue of their own, which also keeps two taps in the order they
were made.

#### Every stage, and whether it finished

The one line that tells the two readings apart. The library reports each
stage starting *and* completing; `stageComplete` was ignored, which left
the panel able to say only which stage began. Both are recorded now, with
how long ago:

```
Stage     audio stream establishment · 12s, not finished   ← ArInit is stuck
Stage     input stream establishment · 9s, not finished    ← something else is
Stage     input stream establishment · finished            ← input is up
```

The words are the library's own, so they match what a host's log calls
the same moment.

#### Does the sound then actually play

Reviewed, because fixing a block that leaves a silence is no fix. What
was already right: the category is `playback`, which is what makes a
phone's silent switch *not* apply, with `mixWithOthers` so a stream does
not silence somebody's music; `AudioQueueStart` runs before any buffer is
enqueued, and `playSamples:count:` cannot race it because the open holds
the lock throughout; the format is interleaved signed 16-bit at the
host's rate with `mBytesPerFrame = channels × 2`, which is exactly what
`opus_multistream_decode` writes and what the buffer size assumes.

Two things were not right:

- **An interrupted session was never taken back.** A call, a timer or
  Siri deactivates the session, and an `AudioQueue` on a dead session
  plays nothing for the rest of the stream. The only thing that used to
  put it back was the backpressure loop in `ArDecodeAndPlaySample`, which
  fires after ten buffers pile up — and nothing piles up when the queue
  is not consuming. There is an `AVAudioSessionInterruptionNotification`
  observer now, and `resume` runs off the notification's thread because
  `setActive:` is a cross-process call.
- **Every failure was swallowed.** `setCategory:`, `setActive:` and
  `AudioQueueStart` were all called with `error:nil` or an ignored
  `OSStatus`. An `AudioQueue` on a session that was never activated
  starts without complaining and plays nothing, which is a silence with
  no symptom. All four now log what went wrong, and `resume` records
  whether it worked so the panel stops claiming sound that is not there.

#### And the tray says all of it

```
Picture   2240 x 1200
Codec     HEVC
Stream    started
Stage     input stream establishment · finished
Touches   58 seen
Input     up · 134 sent
Audio     started
```

Seven facts, and the last two say "no" rather than going quiet — a line
that disappears when the answer is bad tells you nothing in exactly the
case it exists for. **Touches** is counted at the top of `touchesBegan`,
before anything decides what the touch meant; **Input** counts what
reached the input path against what the library took, so "40 seen · not up
· 0 sent · 40 not sent · last answer -2" is a working finger and a wire
that is not there. `StreamDetails` is in DuskKit and tested, including a
test that it can carry no address, no machine name and nothing that looks
like a key.

On a phone held landscape the panel sits beside the keys rather than under
them — the rows of keys and the lines of Details stacked are taller than
the screen, and the tray must not run under the on-screen keyboard, which
hides the one button that would put the keyboard away.

### A Mac that was asleep

Traced from a failed connect, and worth writing down in full because none of
it is guessable from the client's side:

1. Asking the host what size it will stream at — port 47850 — **wakes its
   display**.
2. The `/launch` follows about a second later.
3. Sunshine's HTTPS thread blocks forever inside `probe_encoders()`, waiting
   for a first frame from a display that is still coming up. The request
   never returns.
4. Its watchdog restarts hosting 70–90 seconds later, and a launch after
   that works, because by then the screen is awake.

**A short fixed delay is not the fix.** The same hang was seen with six
seconds between the wake and the launch. And the hosts people already have
will behave this way until there is a desktop release they have taken, so
this is handled on the client:

- `dusk_core::launch::LaunchError::TimedOut` tells a launch that got no
  answer apart from one that was refused — `launch_failure` reads
  `is_timeout` *and* the `io::ErrorKind::TimedOut` that can arrive from the
  layer below. Both it and `Unreachable` now carry a `kind` through
  `dusk-ffi` to `DuskError.timedOut` and `DuskError.unreachable`.
- `DuskKit.HostWaking` decides what to do, with the time passed in rather
  than read. Only a host that said it runs macOS; a timeout starts the wait;
  a refused connection counts only *after* a timeout in the same attempt,
  because the minute the watchdog spends restarting is a minute of refusals;
  about 150 seconds in total, with 5 between tries and the last try having
  to start inside the budget rather than merely be considered inside it.
- `StreamViewController.launch` is a loop rather than a recursive
  `connect()`, so one try at a time and so the two things a retry must not
  reset — the connecting screen and the deadline — are not reset.
  `hostScreen` is asked again before every try, which is what keeps the
  Mac's screen awake.
- `needsCancel` is set *before* the launch, not after: a launch that times
  out here may well have worked over there, so leaving still sends
  `/cancel`, and the next try rejoins with `/resume` because the host then
  says it is busy.
- Backgrounding mid-wait is the existing interrupted path — `tearDownConnection`
  bumps `attempt`, which is what the loop checks.
- Past the limit it fails with `StreamFailure.didNotWake`, which offers Try
  again, honestly: by the time anyone reads it the screen has very likely
  finished waking.

The connecting screen also gained a **Cancel** button, for every host and
not just a slow one. Before this there was no way off it at all short of
killing the app, which a two-minute wait makes unacceptable rather than
merely untidy.

### The rounded corners eat the desktop's own

A display's corners, and on iPadOS 26 a window's, run over the picture — and
what is in a desktop's corners is the start button and the clock. So by
default the picture is aspect-fitted into the part of the view that clears
them, and the host is asked for a size *that* shape rather than the view's,
so there are no bars on top of the corners.

Where the clearance comes from:

| | |
|---|---|
| iOS 26 and later | `UIViewLayoutRegion.safeArea(cornerAdaptation: .horizontal)` through `UIView.edgeInsets(for:)` — the SDK's own answer, asked on the horizontal axis because a desktop is wider than it is tall and narrowing costs less picture than shortening |
| Before it | the plain safe area, which on a phone in landscape is the island and the corners |

The home indicator's inset is given back — a taskbar under it is perfectly
readable, and 20 points of height is more than it is worth — while anything
the corner adaptation adds *beyond* it is kept. The top is not given back,
because on an iPadOS window that is where the system's window controls are.

**Fill screen / Fit screen** in the controls tray takes the whole view
instead, remembered in `UserDefaults` per device. The picture changes at once
with its aspect kept; the host is not asked for a new size, because asking
means relaunching the session and a few pixels of bar until the next
connection is the better trade. A window resized mid-stream keeps its
session and the picture is refitted — `layoutSubviews` does it and nothing
there touches the connection.

Nothing here is measured on an iPad running iPadOS 26 in a resized window;
the API is the documented one and the behaviour is simulator-only so far.

### Smaller, and known

- The **on-screen keyboard** sends a character at a time through
  `KeyboardSupport`'s table. A key that table does not know is dropped
  silently.
- **Controllers** are not wired up at all. They come free with upstream's
  `ControllerSupport`, which is not vendored, and a desktop client is the
  wrong place to start.

## Five certificates, one phone, locked out

The worst bug so far, and worth the whole of its causal chain because not
one link in it is visible from the device.

A Windows host ended up listing this phone's **one** certificate five
times. Sunshine answers 401 to a certificate that matches more than one
entry in its list, so the phone was locked out of a machine it had paired
with perfectly well — and `/cancel` was refused with the same 401, which is
how a session came to be left open and a monitor left off.

Where the five came from:

1. Someone opens a stream. The host is busy with `/launch`.
2. A busy host's HTTPS port answers nobody, so the merged probe comes back
   with pairing `.unknown` — "it did not say".
3. `HostRegistry.due` treated **every** state other than `.paired` as a
   reason to pair, `.unknown` included.
4. The grid was still polling underneath the stream, so it paired again.
5. A PIN pairing *appends* an entry. Round and round.

Four changes, each closing one link:

- **Only the host's own `.notPaired` starts an automatic pairing.**
  `.unknown` is what a busy host, a dropped probe and a machine mid-restart
  all look like, and none of them is an invitation.
- **Never automatically with a machine `PairedHosts` already knows.** A 401
  from one of those may *be* the duplicate problem, and pairing again makes
  it worse. Those wait for somebody to press the button. The one exception
  is a certificate the host took and then lost, which real hosts do: one
  follow-up attempt, with a PIN, and only in the run that watched the
  certificate go in — `pairings` is in memory, so a relaunch leaves nothing
  to follow up.
- **The grid stops entirely while a stream screen is up**, connecting and
  waking included, and sweeps once on the way back rather than leaving a
  screenful of cards saying "Checking".
- **`pairNow` probes before it pairs.** `.paired` stops; `.unknown` says the
  machine is not answering right now and sends nothing. The card's
  Pair/Pair again button is only drawn for `.notPaired` for the same
  reason.

The other way to send two pairings for one machine is a person pressing
Pair while an automatic one runs — the card hides the button, but the page
polls every two seconds. `claimForPinPairing` puts the PIN path behind the
same per-machine lock the automatic one uses. Two rows for one machine
before they fold take the same lock, and a machine with no `uniqueID` yet
is not paired with at all.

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
