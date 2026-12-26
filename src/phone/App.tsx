import { useCallback, useEffect, useState } from "react";

import { Dusk, type GridState, type Machine } from "./dusk";
import { Icon } from "../components/Icon";
import { AddMachine } from "./AddMachine";
import { MachineCard, machineState } from "./MachineCard";
import { PairSheet, type Pairing } from "./PairSheet";

/** Machines that can be used first, then by name, as the desktop lists them. */
function sorted(machines: Machine[]): Machine[] {
  return [...machines].sort(
    (a, b) => machineState(a).order - machineState(b).order || a.name.localeCompare(b.name),
  );
}

function reason(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function Masthead() {
  return (
    <header className="axi-mast">
      <div className="axi-mast__in">
        <span className="axi-brand">
          <svg className="dusk-mark" viewBox="0 0 64 64" aria-hidden="true" focusable="false">
            <mask id="dusk-crescent">
              <circle cx="30" cy="32" r="23" fill="#fff" />
              <circle cx="40" cy="32" r="20" fill="#000" />
            </mask>
            <circle cx="30" cy="32" r="23" fill="#DCE3EE" mask="url(#dusk-crescent)" />
            <circle cx="40" cy="32" r="10.5" fill="var(--axi-accent)" />
          </svg>
          <span className="axi-brand__name">
            Dusk
            <small>All your machines</small>
          </span>
        </span>
      </div>
    </header>
  );
}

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
  const [adding, setAdding] = useState(false);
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
        if (live) setFailure(reason(err));
      }
      if (live) timer = setTimeout(poll, 2000);
    };

    (async () => {
      try {
        await Dusk.prepareIdentity();
        await Dusk.start();
      } catch (err) {
        if (live) setFailure(reason(err));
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
        p ? { ...p, state: wrongPin ? "wrongPin" : "failed", why: reason(err) } : null,
      );
    }
  }, []);

  const machines = sorted(state.machines);

  return (
    <>
      <Masthead />
      <main className="axi-page dusk-page">
        {failure && (
          <div className="axi-notice axi-notice--danger dusk-notice" role="alert">
            <span className="axi-notice__icon" aria-hidden="true">
              !
            </span>
            <p>{failure}</p>
          </div>
        )}

        <section>
          <div className="dusk-section__head">
            <h2 className="axi-eyebrow">
              Your machines
              {machines.length > 0 && <span className="dusk-count">{machines.length}</span>}
            </h2>
            <button
              type="button"
              className="axi-btn axi-btn--sm dusk-row__end"
              onClick={() => setAdding(true)}
            >
              <Icon name="plus" />
              Add machine
            </button>
          </div>

          {machines.length > 0 ? (
            <div className="axi-grid dusk-grid">
              {machines.map((machine) => (
                <MachineCard
                  key={machine.id}
                  machine={machine}
                  onPair={() => void beginPairing(machine)}
                />
              ))}
            </div>
          ) : state.searching ? (
            <span className="axi-row dusk-looking">
              <span className="axi-spinner" />
              Looking for machines
            </span>
          ) : (
            <div className="axi-panel dusk-empty axi-stack">
              <strong>No machines yet</strong>
              <p className="axi-ink-dim dusk-empty__body">
                Nothing answered on this network. Check that Dusk may use the local network in
                Settings. A machine reached over a VPN has to be added by address.
              </p>
            </div>
          )}
        </section>
      </main>

      {adding && (
        <AddMachine
          onAdd={(address) => Dusk.addManual({ address })}
          onClose={() => setAdding(false)}
        />
      )}
      {pairing && <PairSheet pairing={pairing} onClose={() => setPairing(null)} />}
    </>
  );
}
