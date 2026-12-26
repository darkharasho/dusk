import type { CSSProperties } from "react";

import { initials } from "../deviceState";
import type { Machine } from "./dusk";

/**
 * One machine, drawn as the desktop draws it. One card per *machine*, not per
 * address: a host on Wi-Fi and a VPN advertises twice, and the registry has
 * already folded those onto one.
 */
export function MachineCard({ machine, onPair }: { machine: Machine; onPair: () => void }) {
  const { label, strip, chipClass } = machineState(machine);
  const { reachability } = machine;
  const online = reachability.kind === "online";

  return (
    <article
      className={`axi-card${strip ? " axi-card--strip" : ""}`}
      style={strip ? ({ "--axi-card-strip": strip } as CSSProperties) : undefined}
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

      {online && machine.pairing !== "paired" && (
        <button
          type="button"
          className={`axi-btn${machine.pairedBefore ? " axi-btn--ghost" : " axi-btn--primary"}`}
          onClick={onPair}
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
