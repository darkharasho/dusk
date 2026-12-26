import { useEffect, useRef, useState, type FormEvent } from "react";

interface Props {
  onAdd(address: string): Promise<void>;
  onClose(): void;
}

/**
 * Add a machine by address. Discovery does not cross most VPN links, so for a
 * machine reached over one this is the normal path and not the fallback.
 */
export function AddMachine({ onAdd, onClose }: Props) {
  const [address, setAddress] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const dialogRef = useRef<HTMLDialogElement>(null);

  useEffect(() => {
    if (!dialogRef.current?.open) dialogRef.current?.showModal();
  }, []);

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (!address.trim() || busy) return;
    setBusy(true);
    setError(null);
    try {
      await onAdd(address.trim());
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
      setBusy(false);
    }
  }

  return (
    <dialog className="axi-modal" ref={dialogRef} aria-labelledby="add-title" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="axi-modal__head">
          <h2 id="add-title">Add a machine</h2>
        </div>
        <div className="axi-modal__body axi-stack">
          <p>For machines Dusk cannot see on its own, like one reached over a VPN.</p>
          <div className="dusk-field">
            <label htmlFor="address">Address</label>
            <input
              id="address"
              className="axi-input"
              value={address}
              onChange={(event) => setAddress(event.target.value)}
              placeholder="192.168.1.40"
              inputMode="url"
              autoCapitalize="none"
              autoCorrect="off"
              autoComplete="off"
              spellCheck={false}
              autoFocus
            />
          </div>
          {error && <p className="axi-ink-danger">{error}</p>}
        </div>
        <div className="axi-modal__foot">
          <button type="button" className="axi-btn axi-btn--ghost" onClick={onClose}>
            Cancel
          </button>
          <button
            type="submit"
            className="axi-btn axi-btn--primary"
            disabled={busy || !address.trim()}
          >
            {busy ? "Adding" : "Add machine"}
          </button>
        </div>
      </form>
    </dialog>
  );
}
