# What is not Dusk's, and where it came from

Everything in this directory is somebody else's work. This file says whose,
which commit, and — for the files that were changed — exactly what was
changed and why, so the next person to pull upstream forward can see the
whole list rather than diffing to find out.

Dusk is GPL-3.0-or-later, as is all of the below, so none of this is a
licence problem. The project rule that the UI never names Sunshine or
Moonlight outside a licence notice is about *the UI*; the code says what it
is.

## moonlight-common-c — the streaming protocol

| | |
|---|---|
| Origin | <https://github.com/moonlight-stream/moonlight-common-c> |
| Commit | `b9260364ceec3cdf41cd617aab11a7a0bdbdbc6c` |
| Form | git submodule at `moonlight-common-c/` |
| Licence | GPL-3.0, `moonlight-common-c/LICENSE.txt` |
| Changed | nothing |

With its own submodules, both pinned by it:

| | |
|---|---|
| `enet` | <https://github.com/cgutman/enet> at `dc2b340ad5014bdda041b331a118410569475e04` |
| `nanors` | <https://github.com/sleepybishop/nanors> at `5c1685d972b1b8c9d1d11891d13b446b38d37415` |

**A submodule rather than a copy** because the whole point of this one is
that it is unmodified: it is pinned by commit, it keeps its own licence and
history, and bumping it is one `git -C` away rather than a re-copy that has
to be diffed. `.github/workflows/ios.yml` checks out submodules
recursively, so no step of the build is manual.

**Not every file of it is compiled.** `scripts/wire-ios-project.rb` leaves
out:

- `Pairing.c` — a pairing API Dusk does not use, because pairing happens in
  `dusk-core` with this device's Keychain identity. It is also the only file
  that includes `expat.h`, so leaving it out drops a whole library.
- `ConnectionTester.c`, `FakeCallbacks.c`, `RecorderCallbacks.c` — a
  connectivity test against a server of the project's own, and two sets of
  stub callbacks. Neither is reachable from what Dusk calls.

## moonlight-ios — the decoder, the audio path and the keyboard

| | |
|---|---|
| Origin | <https://github.com/moonlight-stream/moonlight-ios> |
| Commit | `e4ba712ac79d5821d16c907625ce9e8f5fd89bcc` |
| Form | selected files, copied into `moonlight-ios/` under their own names |
| Licence | GPL-3.0, `moonlight-ios/LICENSE.txt` |

**Copied rather than a submodule**, which is the opposite choice from
moonlight-common-c and for the opposite reason: these files had to be
changed. A submodule cannot be, and carrying patches against one is worse
than carrying the files. Upstream names are kept exactly so that
`diff ios/vendor/moonlight-ios/Connection.m <upstream>/Limelight/Stream/Connection.m`
is the whole review.

**What was brought in, and nothing else.** Not the host list, not pairing,
not the settings screen, not the storyboards, not the Core Data model, not
the on-screen game controls:

| File | What it is |
|---|---|
| `Connection.h`, `Connection.m` | Drives `LiStartConnection` and holds the C callbacks |
| `ConnectionCallbacks.h` | The protocol those callbacks report through |
| `StreamConfiguration.h`, `.m` | A bag of session settings |
| `VideoDecoderRenderer.h`, `.m` | VideoToolbox decode into an `AVSampleBufferDisplayLayer` |
| `KeyboardSupport.h`, `.m` | USB HID keycodes for `UIKey` and `UIPress` |
| `Logger.h`, `.m` | `Log(LOG_E, …)`, which the above call |

### Every change, by file

Each is marked `// DUSK:` in the source as well.

**All six headers** — upstream has a prefix header
(`Limelight-Prefix.pch`) that imports UIKit and Foundation into every file
in the project. Dusk's app target has no prefix header, so each vendored
header now imports what it uses. `Connection.m` and
`VideoDecoderRenderer.m` import `Logger.h` for the same reason.

**`Connection.m`**

1. **SDL3 is gone.** It was used for exactly one thing — opening a 16-bit
   PCM output device and pushing frames at it — and brought a 30 MB embedded
   framework with it. `ArInit`, `ArCleanup` and `ArDecodeAndPlaySample` now
   call `DuskAudioRenderer` (`ios/Stream/`), which is AudioQueue. The Opus
   decoding either side of it is untouched, as is the 30 ms backpressure
   rule, which matters: without it the sound runs seconds ahead of the
   picture.

   **`ArInit` cannot block.** The audio device and the `AVAudioSession`
   calls in front of it now open on a serial queue of the renderer's own
   and `ArInit` returns at once — measured at 0.0–1.0 ms in every condition
   `ios/App/AppTests/AudioStartTests.swift` can produce. moonlight-common-c starts video, then audio, then
   input, and `ArInit` is on that path: anything slow in it is a session
   with a picture and no input at all, because until the input stream is up
   every `LiSend…` answers -2. `setCategory:` and `setActive:` both cross
   to another process and the first activation after launch is the slow
   one. Upstream also failed the whole session when the device would not
   open; a desktop with no sound is still a desktop, and a phone call is an
   ordinary reason for it. `stageComplete` is no longer a no-op either —
   it reports through to `ConnectionCallbacks`, because a stage that
   started and never completed is the only thing that names what is
   stuck.
2. **`Utils.h` is gone**, which was two functions deep.
   `isActiveNetworkVPN` is copied verbatim into this file as
   `DuskActiveNetworkIsVPN` — Dusk's remote story is "LAN or your own VPN",
   so that branch is the common case here rather than an edge.
   `addressPortStringToAddress` is dropped: Dusk resolves a host to a bare
   address before anything is probed and carries the port separately, so
   there was nothing for it to strip.
3. **`terminateThen:` was added**, next to `terminate`, which now calls
   it. `LiStopConnection()` runs on a queue of its own, so `terminate`
   returns long before the client has let go. Dusk sends the host a
   `/cancel` on the way out of a session it started, and a cancel that
   overtakes the stop reaches a host that still has a client attached to
   the session it is being asked to close — which is one way a host comes
   to answer a cancel with a refusal. Four lines; `terminate` behaves
   exactly as it did.
4. **Stopping and restarting is safe.** The renderer and callbacks are
   installed in `main` under the lock rather than in `init`, a cancelled
   operation does not connect, the audio backpressure wait has a limit, and a
   device with no audio to give streams without sound.
5. `AVFoundation` and `CFNetwork` are imported explicitly, having arrived
   through SDL's headers and the prefix header respectively.

**`VideoDecoderRenderer.m`**

1. **FFmpeg is gone, and with it the AV1 path.** `libavcodec`,
   `libavformat` and `libavutil` were linked for one job: turning an AV1
   sequence header into an `av1C` configuration box, in
   `getAv1CodecConfigurationBox:` and
   `createAV1FormatDescriptionForIDRFrame:`. Dusk offers the host HEVC and
   H.264 only, so neither function could ever be called. Both are deleted
   and the `VIDEO_FORMAT_MASK_AV1` branch of `submitDecodeBuffer:` now asks
   for an IDR frame and logs, where upstream called `abort()` on an
   unsupported codec — aborting the app is not an answer to give someone
   holding a phone. H.264 and HEVC are untouched, down to the Annex B
   length-prefix fixup.
2. **`StreamView` is `UIView<DuskVideoSurface>`.** Upstream's view carries
   on-screen game controls, a hidden text field and a touch handler; all the
   renderer ever reads from it is `getVideoAreaSize`, so that one method is
   a protocol (`ios/Stream/DuskVideoSurface.h`) and Dusk's view is ordinary
   Swift. The call is renamed `duskVideoAreaSize`.
3. **`duskVideoFormat` was added**, a one-line accessor for the
   `VIDEO_FORMAT_*` the host chose. Dusk offers two codecs and shows the
   answer in its own Details panel, where it is the difference between a
   host that resized its display and one that padded 800x600 into the
   stream; upstream never had to report it.
4. **The layer is centred on the picture, not on the view.**
   `reinitializeDisplayLayer` set `displayLayer.position` from the view's
   own midpoint, which upstream could because its video area was always the
   whole view. Dusk aspect-fits the picture into the part of the view that
   clears the display's rounded corners, so the two centres differ; the
   protocol gained `duskVideoAreaCentre` and that line reads it. One line
   changed, nothing else in the method.

**`StreamConfiguration`, `ConnectionCallbacks`, `KeyboardSupport`,
`Logger`** — unchanged apart from the imports above. `StreamConfiguration`
keeps properties Dusk never sets (`swapABXYButtons`, `multiController`);
trimming them would be a change for its own sake and would make the next
upstream diff noisier.

## libopus and libcrypto — not in this repository

Fetched by `scripts/fetch-ios-deps.sh` into `deps/`, which is gitignored.
They come from
<https://github.com/moonlight-stream/moonlight-mobile-deps> at tag `v4` —
the same prebuilt release moonlight-ios itself builds against — and the
archive's SHA-256 is pinned in the script.

- **libopus** (BSD-3-Clause) decodes the audio. moonlight-common-c carries no
  audio decoder; the client is expected to bring one.
- **libcrypto** (Apache-2.0) is what `PlatformCrypto.c` uses for the AES-CBC
  and AES-GCM that the control stream, the input stream and RTSP are
  encrypted with. Writing that against CommonCrypto instead was considered
  and rejected: it is the one part of this that cannot be tested without a
  real host, and a hand-ported crypto backend is the worst possible place
  for a difference from upstream to hide.

The archive also carries FFmpeg, SDL3, libexpat and tvOS slices. None of
those are extracted — see the three sections above for why each is not
needed.
