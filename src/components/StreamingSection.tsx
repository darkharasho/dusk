import { useEffect, useState } from "react";
import {
  setBitrate,
  setClipboardSharing,
  setCodec,
  setFps,
  setFollowHostPointer,
  setPointerNotGames,
  setFreeCursor,
  setHostAudio,
  setResolution,
  setSystemKeys,
} from "../api";
import { Toggle } from "./StartupSection";
import type { Codec, Resolution, Snapshot } from "../types";
import { describe } from "../errors";
import { OVERLAY_HOTKEY } from "../hotkeys";

/** The choices, keyed by what the select holds. */
export const CHOICES: { value: string; label: string; resolution: Resolution }[] = [
  { value: "host", label: "Match the host's screen", resolution: { kind: "matchHost" } },
  { value: "here", label: "Match this screen", resolution: { kind: "matchThisDisplay" } },
  { value: "720", label: "720p · 1280 × 720", resolution: { kind: "fixed", width: 1280, height: 720 } },
  { value: "1080", label: "1080p · 1920 × 1080", resolution: { kind: "fixed", width: 1920, height: 1080 } },
  { value: "1440", label: "1440p · 2560 × 1440", resolution: { kind: "fixed", width: 2560, height: 1440 } },
  { value: "2160", label: "4K · 3840 × 2160", resolution: { kind: "fixed", width: 3840, height: 2160 } },
];

export function valueOf(resolution: Resolution): string {
  const match = CHOICES.find(
    (c) =>
      c.resolution.kind === resolution.kind &&
      (resolution.kind !== "fixed" ||
        (c.resolution.kind === "fixed" &&
          c.resolution.width === resolution.width &&
          c.resolution.height === resolution.height)),
  );
  return match?.value ?? "custom";
}

function detail(resolution: Resolution): string {
  switch (resolution.kind) {
    case "matchHost":
      return "Streams come at the size of the screen you are streaming, so the picture fills it edge to edge. A machine without Dusk streams at 1080p.";
    case "matchThisDisplay":
      return "Streams come at the size of the screen Dusk is on here. A host with a differently shaped screen gets bars down its sides.";
    case "fixed":
      return "Every stream comes at this size, whatever the screens at either end.";
  }
}

/** Fixed rates, in Mbps. Automatic is offered alongside. */
export const BITRATES = [5, 10, 20, 30, 50, 80, 120, 150];

function bitrateDetail(kbps: number | null): string {
  if (kbps === null) {
    return "Each stream picks a rate to suit its size and frame rate. Set one yourself to go easier on a busy network, or to sharpen the picture on a fast one.";
  }
  return `Streams use up to ${kbps / 1000} Mbps. Lower it if the picture stutters or freezes; raise it if it looks blocky and your network has room.`;
}

/** Fixed frame rates. Automatic is offered alongside. */
export const FRAME_RATES = [30, 60, 90, 120, 144, 240];

function fpsDetail(fps: number | null): string {
  if (fps === null) {
    return "Each stream uses the client's own default, usually 60. Raise it for smoother motion on a fast screen; a host or network that cannot keep up just sends fewer frames.";
  }
  return `Streams ask for up to ${fps} frames a second. The host sends fewer if it cannot encode that fast, so a cap higher than it can reach does no harm.`;
}

/**
 * What following the host's pointer does, and the three things about it
 * someone needs to know before turning it on.
 *
 * All three are caveats, which is unusual for help text and is the point.
 * Which windows want the pointer is a guess from being fullscreen plus the
 * window's class, because the signal every other remote-desktop tool uses —
 * the host's cursor being hidden — is not visible to anything but the
 * compositor on Wayland. The guess was wrong within five minutes of its
 * first real run, on a fullscreen chat window. Windows hosts do better: they
 * report a confined or hidden cursor, which is read first. So: say it is a
 * guess, say which machines can do it at all, and say how to override it.
 */
export function followPointerDetail(): string {
  return [
    "A game that takes the mouse gets movement rather than a pointer, and the desktop gets the pointer back when the game is done — so the switch above stops having to be right for both.",
    `Which windows want the mouse is worked out from the window being fullscreen, so something fullscreen that is not a game can take the pointer too. ${OVERLAY_HOTKEY.replace(" + O", " + M")} puts the mode back and keeps it for the rest of the session.`,
    "This is set on the machine being streamed from, not the one watching. It works on Windows machines and machines running KDE, the ones that can be asked what they have in focus; elsewhere it stays on and never does anything.",
  ].join(" ");
}

/**
 * What letting the pointer go buys and costs, including the two parts that
 * are each easy to mistake for a bug.
 *
 * The mode reaches the client as a launch argument, so a stream already
 * running keeps whatever it started with: flipping this and watching a live
 * stream ignore it reads as a switch that does nothing.
 *
 * And it decides whether the floating in-stream handle can be clicked at
 * all. A stream that holds the pointer locks the cursor, so there is nothing
 * to aim at the handle with and the client hit-tests nothing — the hotkey is
 * the only way into the overlay. Nothing about this screen hints at that
 * unless it is said here.
 *
 * `contradicted` is a stream running right now in the other mode, which is
 * the only time the gap between this switch and what is on screen is worth
 * spending a sentence on. Merely streaming is not enough: a stream that
 * already agrees needs no explaining.
 */
export function cursorDetail(contradicted: boolean): string {
  return [
    "The mouse stays a pointer rather than being taken over by the stream, so it can move off a fullscreen stream onto another screen without leaving it.",
    "This applies to streaming the desktop. Launching anything else holds the pointer either way, because a game that turns the camera with the mouse cannot use a free one — per-machine settings can override that both ways.",
    `With the pointer held the floating in-stream handle cannot be clicked, and ${OVERLAY_HOTKEY} opens its menu instead.`,
    contradicted
      ? "The stream running now launched the other way and keeps it until it ends; this takes effect the next time you connect."
      : "Takes effect the next time you connect.",
  ].join(" ");
}

/**
 * What this machine's keyboard calls the key, since the setting is read on
 * the machine the keys are pressed on rather than the one they end up at.
 */
export const SUPER_KEY = /Mac/.test(navigator.userAgent) ? "Command" : "the Windows key";

/**
 * Why Super is a setting at all, and what it costs while it is on.
 *
 * The thing worth saying first is that a lone Super press is the one key the
 * client keeps for this machine, so from inside a fullscreen game there is
 * otherwise no way to reach the other machine's Start menu — which is the
 * whole reason someone comes looking for this.
 *
 * The cost is the same trade seen from the other side, and it is sharp
 * enough to name: the keys this machine switches and closes its own windows
 * with go to the stream too. So the way back out is spelled, because a
 * person who has just lost Alt+Tab is in no position to go hunting for it.
 */
export function systemKeysDetail(): string {
  return [
    `${SUPER_KEY} normally acts on this machine, so a fullscreen game has no way to reach the other machine's Start menu.`,
    "On, it goes to the stream instead, along with the shortcuts built on it — switching windows, closing them — for as long as the stream holds the pointer.",
    `That is this machine's own window switching gone while you stream: ${OVERLAY_HOTKEY} opens the in-stream menu, and Release the mouse there hands the keys back with the pointer.`,
    "For a one-off press there is no need for any of this: the same menu has a Super row that taps it on the other machine and takes nothing away from here.",
    "Takes effect the next time you connect.",
  ].join(" ");
}

export const CODECS: { value: Codec; label: string; detail: string }[] = [
  { value: "auto", label: "Automatic", detail: "The two machines settle on the best format both can handle in hardware." },
  { value: "h264", label: "H.264", detail: "Every machine can play it, but it needs the most data for a sharp picture." },
  {
    value: "hevc",
    label: "HEVC (H.265)",
    detail: "A sharper picture than H.264 for the same data. Both machines need graphics hardware that supports it.",
  },
  {
    value: "av1",
    label: "AV1",
    detail: "The sharpest for the data it uses, on recent graphics hardware only. Both machines need to support it.",
  },
];

/** How streams from this machine look. */
export function StreamingSection({ snapshot }: { snapshot: Snapshot }) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const current = snapshot.resolution;
  const value = valueOf(current);
  const bitrate = snapshot.bitrateKbps;
  // A rate set some other way still shows as itself.
  const bitrateCustom = bitrate !== null && !BITRATES.includes(bitrate / 1000);
  const fps = snapshot.fps;
  // A rate set some other way still shows as itself.
  const fpsCustom = fps !== null && !FRAME_RATES.includes(fps);
  const codec = CODECS.find((c) => c.value === snapshot.codec) ?? CODECS[0];
  // A stream on screen right now in the mode this switch does not say. Read
  // from the stream rather than from `streamingHere` and the setting, because
  // the stream is the only thing that knows what it was launched with.
  const contradicted = snapshot.devices.some(
    (d) => d.streamFreeCursor != null && d.streamFreeCursor !== snapshot.freeCursor,
  );

  async function save(change: () => Promise<void>) {
    setBusy(true);
    setError(null);
    try {
      await change();
    } catch (err) {
      setError(describe(err));
    } finally {
      setBusy(false);
    }
  }

  function choose(next: string) {
    const choice = CHOICES.find((c) => c.value === next);
    if (choice) void save(() => setResolution(choice.resolution));
  }

  return (
    <div className="axi-panel axi-stack">
      <div className="dusk-setting">
        <div className="dusk-field">
          <label htmlFor="stream-resolution">Resolution</label>
          <select
            id="stream-resolution"
            className="axi-select"
            value={value}
            disabled={busy}
            onChange={(e) => choose(e.target.value)}
          >
            {/* A size set some other way still shows as itself, rather than
                as whichever option happens to come first. */}
            {value === "custom" && current.kind === "fixed" && (
              <option value="custom">
                {current.width} × {current.height}
              </option>
            )}
            {CHOICES.map((c) => (
              <option key={c.value} value={c.value}>
                {c.label}
              </option>
            ))}
          </select>
        </div>
        <p className="axi-ink-dim">{detail(current)}</p>
      </div>

      <div className="dusk-setting">
        <div className="dusk-field">
          <label htmlFor="stream-bitrate">Bitrate</label>
          <select
            id="stream-bitrate"
            className="axi-select"
            value={bitrate === null ? "auto" : String(bitrate)}
            disabled={busy}
            onChange={(e) => {
              const next = e.target.value === "auto" ? null : Number(e.target.value);
              void save(() => setBitrate(next));
            }}
          >
            <option value="auto">Automatic</option>
            {bitrateCustom && <option value={String(bitrate)}>{bitrate / 1000} Mbps</option>}
            {BITRATES.map((mbps) => (
              <option key={mbps} value={String(mbps * 1000)}>
                {mbps} Mbps
              </option>
            ))}
          </select>
        </div>
        <p className="axi-ink-dim">{bitrateDetail(bitrate)}</p>
      </div>

      <div className="dusk-setting">
        <div className="dusk-field">
          <label htmlFor="stream-fps">Frame rate</label>
          <select
            id="stream-fps"
            className="axi-select"
            value={fps === null ? "auto" : String(fps)}
            disabled={busy}
            onChange={(e) => {
              const next = e.target.value === "auto" ? null : Number(e.target.value);
              void save(() => setFps(next));
            }}
          >
            <option value="auto">Automatic</option>
            {fpsCustom && <option value={String(fps)}>{fps} fps</option>}
            {FRAME_RATES.map((rate) => (
              <option key={rate} value={String(rate)}>
                {rate} fps
              </option>
            ))}
          </select>
        </div>
        <p className="axi-ink-dim">{fpsDetail(fps)}</p>
      </div>

      <div className="dusk-setting">
        <div className="dusk-field">
          <label htmlFor="stream-codec">Video codec</label>
          <select
            id="stream-codec"
            className="axi-select"
            value={codec.value}
            disabled={busy}
            onChange={(e) => {
              const next = e.target.value as Codec;
              void save(() => setCodec(next));
            }}
          >
            {CODECS.map((c) => (
              <option key={c.value} value={c.value}>
                {c.label}
              </option>
            ))}
          </select>
        </div>
        <p className="axi-ink-dim">{codec.detail}</p>
      </div>

      <Toggle
        id="stream-free-cursor"
        label="Let the pointer leave the stream"
        detail={cursorDetail(contradicted)}
        on={snapshot.freeCursor}
        disabled={busy}
        onChange={(on) => void save(() => setFreeCursor(on))}
      />

      <Toggle
        id="stream-follow-host-pointer"
        label="Follow what the other machine has in focus"
        detail={followPointerDetail()}
        on={snapshot.followHostPointer}
        disabled={busy}
        onChange={(on) => void save(() => setFollowHostPointer(on))}
      />

      {/* Only while following is on: a list of exceptions to a rule that is
          not running is a thing to wonder about rather than a thing to use. */}
      {snapshot.followHostPointer && (
        <NotGames
          classes={snapshot.pointerNotGames}
          disabled={busy}
          onSave={(classes) => void save(() => setPointerNotGames(classes))}
        />
      )}

      <Toggle
        id="stream-system-keys"
        label={`Send ${SUPER_KEY} to the other machine`}
        detail={systemKeysDetail()}
        on={snapshot.systemKeys}
        disabled={busy}
        onChange={(on) => void save(() => setSystemKeys(on))}
      />

      <Toggle
        id="stream-host-audio"
        label="Play the sound on the host too"
        detail="The machine you are streaming plays the sound through its own speakers as well as sending it here. Leave it off unless someone is sitting at that machine: it makes the host hold its own sound device open for the whole stream, which can take a Bluetooth headset shared between the two machines away from this one."
        on={snapshot.hostAudio}
        disabled={busy}
        onChange={(on) => void save(() => setHostAudio(on))}
      />

      <Toggle
        id="stream-clipboard"
        label="Share clipboard while streaming"
        detail="Text you copy on either machine can be pasted on the other while a stream is running."
        on={snapshot.clipboardSharing}
        disabled={busy}
        onChange={(on) => void save(() => setClipboardSharing(on))}
      />
      {error && <p className="axi-ink-danger">{error}</p>}
    </div>
  );
}

/**
 * The classes this machine never treats as a game.
 *
 * A textarea of one class per line rather than a tag editor, because of where
 * the names come from: when something fullscreen takes the pointer and should
 * not have, that machine's log names the class it decided on, and the thing
 * to do with a name you have just read is paste it.
 *
 * Edited locally and saved on a press. A list that saved on every keystroke
 * would write a half-typed class to disk and, worse, act on it.
 */
function NotGames({
  classes,
  disabled,
  onSave,
}: {
  classes: string[];
  disabled: boolean;
  onSave(classes: string[]): void;
}) {
  const saved = classes.join("\n");
  const [text, setText] = useState(saved);

  // Someone else's edit, or another machine's, should land here rather than
  // being held off by whatever is in the box.
  useEffect(() => setText(saved), [saved]);

  const dirty = text !== saved;

  return (
    <div className="dusk-setting">
      <div className="dusk-field">
        <label htmlFor="stream-not-games">Never treat these as a game</label>
        <textarea
          id="stream-not-games"
          className="axi-input"
          rows={4}
          spellCheck={false}
          value={text}
          disabled={disabled}
          placeholder={"org.telegram.desktop\nmpv"}
          onChange={(e) => setText(e.target.value)}
        />
      </div>
      <p className="axi-ink-dim">
        One window class per line. When something fullscreen takes the mouse and
        shouldn&rsquo;t have, that machine&rsquo;s log names the class it decided on — paste it
        here and it is never a game again. Takes effect on the next window change,
        not the next stream.
      </p>
      <div className="axi-row">
        <button
          type="button"
          className="axi-btn axi-btn--sm"
          disabled={disabled || !dirty}
          onClick={() => onSave(text.split("\n"))}
        >
          {dirty ? "Save the list" : "Saved"}
        </button>
      </div>
    </div>
  );
}
