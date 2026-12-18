import { registerPlugin } from "@capacitor/core";

/**
 * The phone's way into `dusk-core`.
 *
 * Everything here is implemented by `ios/App/App/DuskPlugin.swift`, which is
 * a thin forwarder onto `DuskKit` — the same Swift the package's own tests
 * exercise against real hosts. Nothing in this file talks to Tauri: the
 * desktop's `src/api.ts` does that, and the two never meet, which is the
 * point of the separate phone build.
 */

/** A machine, as a card shows it. Mirrors `DuskKit.Machine`. */
export interface Machine {
  /** Sunshine's own id once the machine has answered; the address until then. */
  id: string;
  address: string;
  uniqueId: string | null;
  name: string;
  /** `online` carries a round-trip time; `offline` carries a reason. */
  reachability:
    | { kind: "online"; rttMs: number }
    | { kind: "offline"; why: string }
    | { kind: "unknown" };
  /** What the *host* says. `unknown` over the plain port, always. */
  pairing: "paired" | "notPaired" | "unknown";
  /** What this device remembers, which is a different claim from `pairing`. */
  pairedBefore: boolean;
  activity:
    | { kind: "idle" }
    | { kind: "hosting"; appId: string | null }
    | { kind: "unknown" };
}

export interface GridState {
  machines: Machine[];
  /** True while looking and nothing has answered — so the view can say
   *  "looking" rather than "no machines", which are different. */
  searching: boolean;
}

export interface DuskPlugin {
  /** Which Dusk the linked library is. A smoke test for the whole bridge. */
  version(): Promise<{ version: string }>;

  /**
   * Read the stored identity, or mint one and store it.
   *
   * Minting is the once-only path: a second certificate is a second client to
   * every host and silently drops every pairing, so this reads first.
   */
  prepareIdentity(): Promise<{ uniqueId: string }>;

  /** Start browsing and probing. Safe to call twice. */
  start(): Promise<void>;
  stop(): Promise<void>;

  /** Everything found so far. Polled rather than pushed, for now. */
  grid(): Promise<GridState>;

  /** Add a machine mDNS cannot reach — a peer of discovery, not a fallback. */
  addManual(options: { address: string }): Promise<void>;

  /**
   * Pair with a machine, showing `pin` on this device for someone to type on
   * that one.
   *
   * **Resolves only once they have typed it**, because Sunshine refuses a PIN
   * nobody is waiting on — so show the PIN before calling this, never after.
   * Rejects with `code: "wrongPin"` for the one failure worth retrying.
   */
  pair(options: { address: string; pin: string }): Promise<{ name: string }>;

  /** A fresh four-digit PIN, zero-padded. */
  generatePin(): Promise<{ pin: string }>;
}

export const Dusk = registerPlugin<DuskPlugin>("Dusk");
