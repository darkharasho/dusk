import { registerPlugin, type PluginListenerHandle } from "@capacitor/core";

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
  /** Its id on its own account, once it has been asked. Not a secret: the
   *  public half of the key it names is on the account's list already. */
  machineId: string | null;
  /** On the owner's account, so it pairs with no PIN. */
  mine: boolean;
  /** A pairing with no PIN is under way. Quiet: nobody has to do anything. */
  isPairing: boolean;
  /** Why the last quiet pairing did not work, in plain words. Shown on the
   *  card so a failure can be read off a screenshot. */
  problem: string | null;
  /** The host took the pairing and is restarting to load it. No button
   *  while this is true: a second pairing over the top of it fails both. */
  finishing: boolean;
  /** It streams, but its Dusk is not answering, so nothing here can pair
   *  without a PIN until someone opens Dusk on it. */
  duskSilent: boolean;
}

/** One machine on the account, as Settings lists them. */
export interface AccountMachine {
  id: string;
  name: string;
  /** It can only ever connect — another phone or tablet. */
  client: boolean;
  thisMachine: boolean;
}

/** The code to type at github.com. */
export interface SignInCode {
  userCode: string;
  verificationUrl: string;
}

/**
 * What the Account screen shows.
 *
 * Deliberately has no token and no key in it, and there is nothing on the
 * bridge that would hand one over: they go from the Rust to the Keychain and
 * never come back up.
 */
export interface AccountView {
  /** False when this build was made without a GitHub client ID. */
  available: boolean;
  user: { login: string; avatarUrl: string } | null;
  machines: AccountMachine[];
  /** A code is on screen and this device is waiting for it to be entered. */
  signingIn: boolean;
  code: SignInCode | null;
  /** How the last attempt ended, if it ended badly. */
  error: string | null;
  /** GitHub has stopped accepting this sign-in, in words for a person. */
  expired: string | null;
  /** The Keychain would not say whether this device is signed in. Shown
   *  instead of the sign-in button, which would otherwise invite a second
   *  identity on the account. */
  unreadable: string | null;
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

  /**
   * Try the automatic way with one of your own machines, now.
   *
   * What Pair calls first on a card that is yours: the quiet path deserves
   * one honest try before anyone is shown a PIN. `paired` false means the
   * PIN is the way in after all.
   */
  pairQuietly(options: { address: string }): Promise<{ paired: boolean }>;

  /** Everything a refresh does, resolving when the sweep really ends. */
  refresh(): Promise<void>;

  /**
   * Whether the grid can be pulled down to refresh.
   *
   * Off on Settings, which is not a list of anything to refresh, and off
   * while a sheet is open, where a pull would drag the page behind it.
   */
  setPullToRefresh(options: { enabled: boolean }): Promise<void>;

  /** Tell the native masthead which tab the page is showing. It is a strip
   *  above the web view rather than part of the page, so that a pull moves
   *  the list and leaves the brand and the tabs where they are. */
  setTab(options: { tab: string }): Promise<void>;

  /** The strip was pressed. The page owns what is drawn, so it is told
   *  rather than asked. */
  addListener(
    event: "duskTab",
    listener: (data: { tab: string }) => void,
  ): Promise<PluginListenerHandle>;

  /** Something happened after the stream screen closed that the person has
   *  to be told — a session the host may still be holding open. One
   *  sentence, already written for a person; the page only shows it. */
  addListener(
    event: "duskNotice",
    listener: (data: { text: string }) => void,
  ): Promise<PluginListenerHandle>;

  /**
   * Everything the Account screen shows.
   *
   * Polled rather than pushed, like the grid: the machine list behind it is
   * read from GitHub at most every few minutes whatever this is called, so
   * asking often costs nothing.
   */
  accountState(): Promise<AccountView>;

  /** Start signing in. Resolves with the code to show; the waiting happens
   *  below, and `accountState` says how it ended. */
  signIn(): Promise<SignInCode>;
  cancelSignIn(): Promise<void>;
  /** Forget the sign-in and take this device off the account's list. */
  signOut(): Promise<void>;
  /** Open github.com/login/device in Safari — a password belongs in a
   *  browser whose address bar you can see. */
  openSignInPage(): Promise<void>;

  /** What this build is: the app's version, and the bridge's. */
  appVersion(): Promise<{ version: string; build: string; core: string }>;

  /**
   * Open a paired machine's desktop, full screen over this page.
   *
   * **Resolves as soon as the view is up, not when the stream connects.**
   * The native view owns the whole screen from that point and says what it is
   * doing itself; a promise that waited would leave the card's tap looking
   * dead for the several seconds a launch can take.
   *
   * Everything the stream needs about the machine is passed in rather than
   * looked up again below: the card is drawn from exactly these fields, and a
   * second copy read out of the registry may have been folded onto another
   * address since the tap.
   */
  startStream(options: {
    address: string;
    name: string;
    /** Sunshine's id, which is what the host's certificate is filed under. */
    uniqueId: string | null;
    /** The last round trip, which decides whether this looks like a LAN. */
    rttMs: number;
  }): Promise<void>;
}

export const Dusk = registerPlugin<DuskPlugin>("Dusk");
