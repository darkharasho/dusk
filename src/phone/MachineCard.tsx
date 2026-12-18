import type { Machine } from "./dusk";

/**
 * One machine. One card per *machine*, not per address: a host on Wi-Fi and a
 * VPN advertises twice, and the registry has already folded those onto one.
 */
export function MachineCard({ machine, onPair }: { machine: Machine; onPair: () => void }) {
  const online = machine.reachability.kind === "online";
  const rtt = machine.reachability.kind === "online" ? machine.reachability.rttMs : null;

  return (
    <li className={`card${online ? "" : " card--away"}`}>
      <div className="card__head">
        <span className="card__name">{machine.name}</span>
        <span className={`chip chip--${state(machine)}`}>{stateLabel(machine)}</span>
      </div>

      <p className="card__address">{machine.address}</p>

      <div className="card__meta">
        {online && rtt !== null && <span className="card__detail">{rtt} ms</span>}
        {machine.reachability.kind === "offline" && (
          <span className="card__detail">{machine.reachability.why}</span>
        )}
        {machine.activity.kind === "hosting" && (
          <span className="card__detail">Busy — someone is streaming from it</span>
        )}
      </div>

      {online && machine.pairing !== "paired" && (
        <button type="button" className="card__action" onClick={onPair}>
          {machine.pairedBefore ? "Pair again" : "Pair"}
        </button>
      )}
    </li>
  );
}

/**
 * What a card says about its machine, in the order a person cares about.
 *
 * Reachability first: whether a host still trusts this device is not worth
 * reporting about a machine that cannot be reached, and claiming it is still
 * paired would be stale rather than true.
 */
function state(machine: Machine): "away" | "paired" | "known" | "new" | "busy" {
  if (machine.reachability.kind !== "online") return "away";
  if (machine.activity.kind === "hosting") return "busy";
  if (machine.pairing === "paired") return "paired";
  // The host would not say over the plain port, but this device remembers.
  if (machine.pairing === "unknown" && machine.pairedBefore) return "known";
  return "new";
}

function stateLabel(machine: Machine): string {
  switch (state(machine)) {
    case "away":
      return "Away";
    case "busy":
      return "Busy";
    case "paired":
      return "Paired";
    case "known":
      return "Paired before";
    case "new":
      return "Not paired";
  }
}
