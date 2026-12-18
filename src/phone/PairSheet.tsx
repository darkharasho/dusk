import type { Machine } from "./dusk";

export interface Pairing {
  machine: Machine;
  pin: string;
  state: "waiting" | "done" | "wrongPin" | "failed";
  why?: string;
}

/**
 * The PIN, shown while the host is asked for it.
 *
 * It is on screen before `pair` is called, never after: that call does not
 * return until the digits have been typed on the host, because Sunshine
 * refuses a PIN nobody is waiting on.
 */
export function PairSheet({ pairing, onClose }: { pairing: Pairing; onClose: () => void }) {
  const { machine, pin, state, why } = pairing;

  return (
    <div className="sheet" role="dialog" aria-modal="true" aria-label={`Pair with ${machine.name}`}>
      <div className="sheet__card">
        {state === "waiting" && (
          <>
            <p className="sheet__lead">
              Type this on <strong>{machine.name}</strong>
            </p>
            <p className="sheet__pin" aria-label={pin.split("").join(" ")}>
              {pin}
            </p>
            <p className="sheet__note">Waiting for it…</p>
          </>
        )}

        {state === "done" && (
          <>
            <p className="sheet__lead">Paired with {machine.name}.</p>
            <p className="sheet__note">It will show as paired on the next check.</p>
          </>
        )}

        {state === "wrongPin" && (
          <>
            <p className="sheet__lead">That PIN did not match.</p>
            <p className="sheet__note">Close this and try pairing again for a fresh one.</p>
          </>
        )}

        {state === "failed" && (
          <>
            <p className="sheet__lead">Pairing did not finish.</p>
            <p className="sheet__note">{why}</p>
          </>
        )}

        <button type="button" className="sheet__close" onClick={onClose}>
          {state === "waiting" ? "Cancel" : "Close"}
        </button>
      </div>
    </div>
  );
}
