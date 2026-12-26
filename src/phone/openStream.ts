import { Dusk, type Machine } from "./dusk";

/**
 * Whether tapping this card should open its desktop.
 *
 * Paired and answering, and nothing else. An unpaired card keeps exactly the
 * behaviour it has — its Pair button — because a tap that opened a
 * full-screen view only to say "pair with this first" is a tap that wasted
 * somebody's time and hid the button that would have worked.
 *
 * `pairedBefore` is not enough on its own: it is what *this device*
 * remembers, and the host may have forgotten the pairing since. But it is
 * enough alongside the host's own answer, which is why both are consulted —
 * a host answering over plain HTTP reports pairing as unknown to everyone,
 * and refusing to stream from a machine this device has paired with because
 * of that would be refusing on a technicality.
 */
export function canOpen(machine: Machine): boolean {
  if (machine.reachability.kind !== "online") return false;
  if (machine.pairing === "notPaired") return false;
  // Mid-pairing, either way round. A host that is restarting to load a
  // pairing it has just taken will refuse a stream, and a quiet pairing in
  // flight is seconds from changing the answer — opening either would be a
  // failure screen for something that was about to work on its own.
  if (machine.isPairing || machine.finishing) return false;
  return machine.pairing === "paired" || machine.pairedBefore;
}

/**
 * Open a machine's desktop.
 *
 * Everything the stream needs is handed over rather than looked up again
 * below the bridge — see `DuskPlugin.startStream`.
 */
export async function openStream(machine: Machine): Promise<void> {
  await Dusk.startStream({
    address: machine.address,
    name: machine.name,
    uniqueId: machine.uniqueId,
    rttMs: machine.reachability.kind === "online" ? machine.reachability.rttMs : 0,
  });
}
