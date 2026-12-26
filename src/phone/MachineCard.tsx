import type { CSSProperties } from "react";

import { initials } from "../deviceState";
import type { Machine } from "./dusk";

/**
 * One machine, drawn as the desktop draws it. One card per *machine*, not per
 * address: a host on Wi-Fi and a VPN advertises twice, and the registry has
 * already folded those onto one.
 */
export function MachineCard({
  machine,
  signedIn,
  onPair,
  onOpen,
}: {
  machine: Machine;
  /** Whether this device has an account at all: the hint about opening Dusk
   *  on a machine is only worth saying to someone who could then pair. */
  signedIn: boolean;
  onPair: () => void;
  /** Tapped to open this machine's desktop. Absent on a card that cannot be
   *  streamed from, which keeps its present behaviour exactly. */
  onOpen?: () => void;
}) {
  const { label, strip, chipClass } = machineState(machine);
  const { reachability } = machine;
  const online = reachability.kind === "online";

  return (
    <article
      className={`axi-card${strip ? " axi-card--strip" : ""}${onOpen ? " dusk-card--open" : ""}`}
      style={strip ? ({ "--axi-card-strip": strip } as CSSProperties) : undefined}
      onClick={onOpen}
      role={onOpen ? "button" : undefined}
      tabIndex={onOpen ? 0 : undefined}
    >
      <div className="axi-card__head">
        <span className="axi-card__glyph" aria-hidden="true">
          {initials(machine.name)}
        </span>
        <span className="axi-card__title">
          <span className="axi-card__name">{machine.name}</span>
        </span>
      </div>

      <p className="dusk-card__address">{machine.address}</p>
      {reachability.kind === "offline" && reachability.why && <p>{reachability.why}</p>}
      {/* Why it has not paired itself, quietly and in the host's own words.
          Without it the only symptom is a PIN turning up, and the reason
          lives in a log nobody holding a phone can read. */}
      {machine.problem && online && machine.pairing !== "paired" && !machine.finishing && (
        <p className="axi-ink-faint dusk-card__problem">{machine.problem}</p>
      )}
      {/* A machine that streams but whose Dusk is not answering. Nothing is
          wrong with it; there is simply one thing to do there, and until it
          is done this device cannot pair with it without a PIN. */}
      {online && machine.duskSilent && signedIn && machine.pairing !== "paired" && (
        <p className="axi-ink-faint dusk-card__problem">
          Open Dusk on this machine to pair without a PIN.
        </p>
      )}

      {/* Only on the host's own "not paired". "Unknown" is what a host
          busy with a launch, or mid-restart, or simply not answering looks
          like, and a pairing started on that guess appends an entry to its
          list — enough of them and the host answers 401 to every one.
          And no button while a pairing is under way or the host is loading
          one: that would be a second pairing over the top of the first. */}
      {online && machine.pairing === "notPaired" && !machine.isPairing && !machine.finishing && (
        <button
          type="button"
          className={`axi-btn${machine.pairedBefore ? " axi-btn--ghost" : " axi-btn--primary"}`}
          onClick={(event) => {
            // Not up to the card. A host answering over plain HTTP reports
            // pairing as unknown, so a machine this device has paired with
            // before can offer Pair *and* be openable — and a tap that did
            // both would open a stream behind a pairing sheet.
            event.stopPropagation();
            onPair();
          }}
        >
          {machine.pairedBefore ? "Pair again" : "Pair"}
        </button>
      )}

      <div className="axi-card__meta">
        <span className={chipClass}>{label}</span>
        {reachability.kind === "online" && (
          <span className="dusk-card__detail">
            {Math.max(1, Math.round(reachability.rttMs))} ms
          </span>
        )}
      </div>
    </article>
  );
}

const OK = { strip: "var(--axi-ok)", chipClass: "axi-chip axi-chip--ok", order: 0 };
const WARN = { strip: "var(--axi-warn)", chipClass: "axi-chip axi-chip--warn", order: 1 };
const NONE = { strip: null, chipClass: "axi-chip", order: 2 };

/**
 * The one verdict a card shows, in the desktop's words and inks
 * (`cardState` in `src/deviceState.ts`), so a machine reads the same on both.
 *
 * Reachability first: whether a host still trusts this device is not worth
 * reporting about a machine that cannot be reached.
 */
export function machineState(machine: Machine) {
  if (machine.reachability.kind === "offline") return { ...NONE, label: "Offline" };
  if (machine.reachability.kind === "unknown") return { ...NONE, label: "Checking" };
  // Quiet, and said before the pairing state it is about to change: nobody
  // has to do anything, and "Not paired · Pairing" would read as a fault.
  if (machine.isPairing) return { ...NONE, label: "Pairing" };
  // The host has taken it and is restarting to load it. Said rather than
  // left as "Not paired", which reads as the pairing having failed.
  if (machine.finishing) return { ...NONE, label: "Finishing pairing" };
  if (machine.activity.kind === "hosting") return { ...OK, label: "In use" };
  switch (machine.pairing) {
    case "paired":
      return { ...OK, label: "Ready" };
    case "notPaired":
      return { ...WARN, label: "Not paired" };
    // The host would not say. "Online" is the claim that can be supported.
    case "unknown":
      return { ...OK, label: "Online" };
  }
}
