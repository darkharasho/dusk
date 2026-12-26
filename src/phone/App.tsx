import { useCallback, useEffect, useRef, useState } from "react";

import { Dusk, type AccountView, type GridState, type Machine } from "./dusk";
import { Icon } from "../components/Icon";
import { AddMachine } from "./AddMachine";
import { MachineCard, machineState } from "./MachineCard";
import { canOpen, openStream } from "./openStream";
import { PairSheet, type Pairing } from "./PairSheet";
import { Settings, type SettingsSection } from "./Settings";

type Tab = "machines" | "settings";

/** Machines that can be used first, then by name, as the desktop lists them. */
function sorted(machines: Machine[]): Machine[] {
  return [...machines].sort(
    (a, b) => machineState(a).order - machineState(b).order || a.name.localeCompare(b.name),
  );
}

function reason(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/**
 * The grid, and the few settings this device has.
 *
 * It cannot host — iOS will not let an app capture another app's screen — so
 * there is no hosting panel and no installer. What is left is the machines
 * you own, whether you can reach them, and the account that lets them pair
 * with this one without a PIN.
 */
export function App() {
  const [state, setState] = useState<GridState>({ machines: [], searching: true });
  const [failure, setFailure] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [pairing, setPairing] = useState<Pairing | null>(null);
  /** Counts up whenever a pairing starts or its sheet closes, so one that is
   *  still running can tell it has been dismissed. */
  const pairAttempt = useRef(0);
  const [tab, setTab] = useState<Tab>("machines");
  const [section, setSection] = useState<SettingsSection>("account");
  const [account, setAccount] = useState<AccountView | null>(null);
  const [prompted, setPrompted] = useState(true);
  /// Something the native side has to say after a stream closed — a
  /// session a machine may still be holding open. Shown here because by
  /// then the stream screen is gone and this is where the person is.
  const [notice, setNotice] = useState<string | null>(null);

  const readAccount = useCallback(async () => {
    try {
      setAccount(await Dusk.accountState());
    } catch {
      // The grid is what matters; an account that cannot be read leaves the
      // prompt hidden rather than putting a second error on the screen.
    }
  }, []);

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
      // The account behind this is read from GitHub at most every few
      // minutes however often it is asked, so it rides the same tick.
      if (live) await readAccount();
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
  }, [readAccount]);

  /**
   * Pairing shows the PIN first and calls `pair` second, because the call
   * does not return until someone has typed it on the host.
   *
   * One of your own machines gets the quiet way first: it is what the grid
   * is trying on its own anyway, and its next attempt may be minutes off.
   * Only when that will not have it is anyone shown a PIN.
   */
  const beginPairing = useCallback(async (machine: Machine) => {
    const attempt = ++pairAttempt.current;
    if (machine.mine) {
      setPairing({ machine, pin: "", state: "trying" });
      try {
        const { paired } = await Dusk.pairQuietly({ address: machine.address });
        if (paired) {
          if (attempt === pairAttempt.current) setPairing({ machine, pin: "", state: "done" });
          return;
        }
      } catch {
        // Fall through to the PIN, which is the whole point of having one.
      }
      // Closed while that was being tried: a PIN now would open the sheet
      // again on someone who has just dismissed it.
      if (attempt !== pairAttempt.current) return;
    }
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

  // The native view explains its own failures. What lands here is the few
  // that stop it opening at all, which would otherwise look like a dead tap.
  const open = useCallback(async (machine: Machine) => {
    setFailure(null);
    try {
      await openStream(machine);
    } catch (err) {
      setFailure(reason(err));
    }
  }, []);

  const closePairing = useCallback(() => {
    pairAttempt.current += 1;
    setPairing(null);
  }, []);

  const machines = sorted(state.machines);
  // Your machines are the ones on your account, not whatever is advertising
  // here. Grouping only once something is known to be yours: signed out, or
  // before the account's list has been read, Dusk cannot tell whose is
  // whose, and a "Your machines" heading over an empty list with your
  // machines sitting below it would be a lie. The desktop does the same.
  const mine = machines.filter((m) => m.mine);
  const others = machines.filter((m) => !m.mine);
  const grouped = mine.length > 0;
  const listed = grouped ? mine : machines;

  // The brand and the tabs are a native strip above this page, so that a
  // pull moves the list and leaves them alone (`MastheadView.swift`). The
  // page still owns which tab is *shown*; the strip is told, and tells.
  useEffect(() => {
    void Dusk.setTab({ tab }).catch(() => {});
  }, [tab]);

  useEffect(() => {
    let stop: (() => void) | undefined;
    let cancelled = false;
    void Dusk.addListener("duskNotice", ({ text }) => {
      setNotice(text);
      setTab("machines");
    }).then((handle) => {
      // eslint-disable-next-line @typescript-eslint/no-unnecessary-condition
      if (cancelled) void handle.remove();
      else stop = () => void handle.remove();
    });
    return () => {
      cancelled = true;
      stop?.();
    };
  }, []);

  useEffect(() => {
    let stop: (() => void) | undefined;
    let cancelled = false;
    void Dusk.addListener("duskTab", ({ tab }) => setTab(tab as Tab)).then((handle) => {
      // eslint-disable-next-line @typescript-eslint/no-unnecessary-condition
      if (cancelled) void handle.remove();
      else stop = () => void handle.remove();
    });
    return () => {
      cancelled = true;
      stop?.();
    };
  }, []);

  // The shell owns the pull, and only the page knows when it makes sense:
  // Settings is not a list of anything to refresh, and a pull under an open
  // sheet drags the list about behind it.
  useEffect(() => {
    const pullable = tab === "machines" && !adding && !pairing;
    void Dusk.setPullToRefresh({ enabled: pullable }).catch(() => {});
  }, [tab, adding, pairing]);

  function openSettings(next: SettingsSection) {
    setSection(next);
    setTab("settings");
  }

  return (
    <>
      {tab === "settings" ? (
        <main className="axi-page dusk-page">
          <Settings
            section={section}
            onSection={setSection}
            account={account}
            onAccountChange={() => void readAccount()}
          />
        </main>
      ) : (
        <main className="axi-page dusk-page">
          {failure && (
            <div className="axi-notice axi-notice--danger dusk-notice" role="alert">
              <span className="axi-notice__icon" aria-hidden="true">
                !
              </span>
              <p>{failure}</p>
            </div>
          )}

          {/* A stream that could not be closed on its host. Dismissible,
              because there is nothing the page can do about it and the
              sentence says what the person can. */}
          {notice && (
            <div className="axi-notice axi-notice--danger dusk-notice" role="alert">
              <div className="axi-stack">
                <p>{notice}</p>
                <div className="axi-row dusk-actions">
                  <button
                    type="button"
                    className="axi-btn axi-btn--sm axi-btn--ghost"
                    onClick={() => setNotice(null)}
                  >
                    Dismiss
                  </button>
                </div>
              </div>
            </div>
          )}

          {/* One line, once, and dismissible. Signing in is worth offering —
              it is what makes these machines pair with no PIN — and not
              worth a banner that cannot be got rid of. */}
          {account && !account.user && account.available && prompted && (
            <div className="axi-notice dusk-notice" role="note">
              <div className="axi-stack">
                <p>Sign in with GitHub and your machines pair without a PIN.</p>
                <div className="axi-row dusk-actions">
                  <button
                    type="button"
                    className="axi-btn axi-btn--sm axi-btn--primary"
                    onClick={() => openSettings("account")}
                  >
                    Sign in
                  </button>
                  <button
                    type="button"
                    className="axi-btn axi-btn--sm axi-btn--ghost"
                    onClick={() => setPrompted(false)}
                  >
                    Not now
                  </button>
                </div>
              </div>
            </div>
          )}

          <section className="dusk-section">
            <div className="dusk-section__head">
              <h2 className="axi-eyebrow">
                Your machines
                {listed.length > 0 && <span className="dusk-count">{listed.length}</span>}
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

            {listed.length > 0 ? (
              <div className="axi-grid dusk-grid">
                {listed.map((machine) => (
                  <MachineCard
                    key={machine.id}
                    machine={machine}
                    signedIn={account?.user != null}
                    onPair={() => void beginPairing(machine)}
                    onOpen={canOpen(machine) ? () => void open(machine) : undefined}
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

          {/* Everything else that can host here. Shown second and plainly,
              because it is the answer to "why is that not in my grid" —
              hiding it would make a housemate's PC look like a bug in
              discovery. Pairing with one still asks for a PIN. */}
          {grouped && others.length > 0 && (
            <section className="dusk-section">
              <div className="dusk-section__head">
                <h2 className="axi-eyebrow">
                  Other machines on this network
                  <span className="dusk-count">{others.length}</span>
                </h2>
              </div>
              <div className="axi-grid dusk-grid">
                {others.map((machine) => (
                  <MachineCard
                    key={machine.id}
                    machine={machine}
                    signedIn={account?.user != null}
                    onPair={() => void beginPairing(machine)}
                    onOpen={canOpen(machine) ? () => void open(machine) : undefined}
                  />
                ))}
              </div>
            </section>
          )}
        </main>
      )}

      {adding && (
        <AddMachine
          onAdd={(address) => Dusk.addManual({ address })}
          onClose={() => setAdding(false)}
        />
      )}
      {pairing && <PairSheet pairing={pairing} onClose={closePairing} />}
    </>
  );
}
