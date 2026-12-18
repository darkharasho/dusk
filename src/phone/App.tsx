import { useCallback, useEffect, useState } from "react";

import { Dusk, type GridState, type Machine } from "./dusk";
import { MachineCard } from "./MachineCard";
import { PairSheet, type Pairing } from "./PairSheet";

/**
 * The grid, and nothing else.
 *
 * This device cannot host — iOS will not let an app capture another app's
 * screen — so there is no hosting panel, no installer and no tray settings.
 * What is left is the machines you own and whether you can reach them.
 */
export function App() {
  const [state, setState] = useState<GridState>({ machines: [], searching: true });
  const [failure, setFailure] = useState<string | null>(null);
  const [pairing, setPairing] = useState<Pairing | null>(null);

  useEffect(() => {
    let live = true;
    let timer: ReturnType<typeof setTimeout> | undefined;

    const poll = async () => {
      try {
        const next = await Dusk.grid();
        if (live) setState(next);
      } catch (err) {
        // A bridge that will not answer is worth saying out loud: every card
        // would otherwise sit at "looking" forever with no reason given.
        if (live) setFailure(String(err));
      }
      if (live) timer = setTimeout(poll, 2000);
    };

    (async () => {
      try {
        await Dusk.prepareIdentity();
        await Dusk.start();
      } catch (err) {
        if (live) setFailure(String(err));
      }
      poll();
    })();

    return () => {
      live = false;
      if (timer) clearTimeout(timer);
      void Dusk.stop();
    };
  }, []);

  /**
   * Pairing shows the PIN first and calls `pair` second, because the call
   * does not return until someone has typed it on the host.
   */
  const beginPairing = useCallback(async (machine: Machine) => {
    const { pin } = await Dusk.generatePin();
    setPairing({ machine, pin, state: "waiting" });
    try {
      await Dusk.pair({ address: machine.address, pin });
      setPairing((p) => (p ? { ...p, state: "done" } : null));
    } catch (err) {
      const wrongPin =
        typeof err === "object" && err !== null && (err as { code?: string }).code === "wrongPin";
      setPairing((p) =>
        p ? { ...p, state: wrongPin ? "wrongPin" : "failed", why: String(err) } : null,
      );
    }
  }, []);

  return (
    <main className="grid">
      <header className="grid__head">
        <h1>My machines</h1>
        {state.searching && state.machines.length === 0 && (
          <span className="grid__looking">Looking…</span>
        )}
      </header>

      {failure && <p className="grid__failure">{failure}</p>}

      {state.machines.length === 0 && !state.searching && !failure && (
        <p className="grid__empty">
          Nothing answered on this network. A machine reached over a VPN may need adding by
          address.
        </p>
      )}

      <ul className="grid__cards">
        {state.machines.map((machine) => (
          <MachineCard key={machine.id} machine={machine} onPair={() => void beginPairing(machine)} />
        ))}
      </ul>

      {pairing && <PairSheet pairing={pairing} onClose={() => setPairing(null)} />}
    </main>
  );
}
