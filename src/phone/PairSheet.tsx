import { useEffect, useRef } from "react";

import type { Machine } from "./dusk";

export interface Pairing {
  machine: Machine;
  pin: string;
  /** `trying` is the quiet way, which one of your own machines gets first
   *  and which shows no PIN because there is nothing for anyone to type. */
  state: "trying" | "waiting" | "done" | "wrongPin" | "failed";
  why?: string;
}

/**
 * The PIN, shown while the host is asked for it.
 *
 * It is on screen before `pair` is called, never after: that call does not
 * return until the digits have been typed on the host, which refuses a PIN
 * nobody is waiting on.
 */
export function PairSheet({ pairing, onClose }: { pairing: Pairing; onClose: () => void }) {
  const { machine, pin, state, why } = pairing;
  const dialogRef = useRef<HTMLDialogElement>(null);

  useEffect(() => {
    if (!dialogRef.current?.open) dialogRef.current?.showModal();
  }, []);

  return (
    <dialog className="axi-modal" ref={dialogRef} aria-labelledby="pair-title" onClose={onClose}>
      <div className="axi-modal__head">
        <h2 id="pair-title">{state === "done" ? "Paired" : `Pair with ${machine.name}`}</h2>
      </div>

      <div className="axi-modal__body axi-stack" aria-live="polite">
        {state === "trying" && (
          <span className="axi-row dusk-looking">
            <span className="axi-spinner" />
            Pairing with {machine.name}
          </span>
        )}
        {state === "waiting" && (
          <>
            <p>Type this PIN on {machine.name}.</p>
            <p className="dusk-pin" aria-label={pin.split("").join(" ")}>
              {pin}
            </p>
            <span className="axi-row dusk-looking">
              <span className="axi-spinner" />
              Waiting for the PIN
            </span>
          </>
        )}
        {state === "done" && <p>This device can now connect to {machine.name}.</p>}
        {state === "wrongPin" && (
          <p>That PIN did not match. Close this and pair again for a new one.</p>
        )}
        {state === "failed" && (
          <>
            <p>Pairing did not finish.</p>
            {why && <p className="axi-ink-danger">{why}</p>}
          </>
        )}
      </div>

      <div className="axi-modal__foot">
        <button
          type="button"
          className={`axi-btn${state === "done" ? " axi-btn--primary" : " axi-btn--ghost"}`}
          onClick={onClose}
        >
          {state === "waiting" || state === "trying" ? "Cancel" : "Close"}
        </button>
      </div>
    </dialog>
  );
}
