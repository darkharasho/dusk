import { useEffect, useState } from "react";

import { Dusk, type AccountView } from "./dusk";
import { Icon, type IconName } from "../components/Icon";

export type SettingsSection = "account" | "about";

const SECTIONS: { id: SettingsSection; label: string; icon: IconName }[] = [
  { id: "account", label: "Account", icon: "user" },
  { id: "about", label: "About", icon: "info" },
];

/**
 * Settings, in the desktop's shape: a rail of sections and one of them at a
 * time (`src/components/SettingsPage.tsx`).
 *
 * Two sections, because two is all this device has. Nothing about streaming
 * is here — there is no stream yet, and a setting that does nothing is worse
 * than a setting that is missing.
 */
export function Settings({
  section,
  onSection,
  account,
  onAccountChange,
}: {
  section: SettingsSection;
  onSection(section: SettingsSection): void;
  account: AccountView | null;
  onAccountChange(): void;
}) {
  return (
    <div className="dusk-settings">
      <nav className="axi-rail__nav axi-rail__nav--quiet dusk-settings__nav" aria-label="Settings">
        {SECTIONS.map((s) => (
          <button
            key={s.id}
            type="button"
            className="axi-rail__item"
            aria-current={section === s.id ? "page" : undefined}
            onClick={() => onSection(s.id)}
          >
            <Icon name={s.icon} />
            {s.label}
          </button>
        ))}
      </nav>

      <section className="axi-stack dusk-settings__body">
        <h2>{SECTIONS.find((s) => s.id === section)?.label}</h2>
        {section === "account" ? (
          <AccountPanel account={account} onChange={onAccountChange} />
        ) : (
          <About />
        )}
      </section>
    </div>
  );
}

/**
 * Signing in with GitHub, so this device and your own machines pair with no
 * PIN. The desktop's Account section, said for one small screen.
 */
function AccountPanel({
  account,
  onChange,
}: {
  account: AccountView | null;
  onChange(): void;
}) {
  const [busy, setBusy] = useState(false);
  const [failure, setFailure] = useState<string | null>(null);

  async function start() {
    setBusy(true);
    setFailure(null);
    try {
      await Dusk.signIn();
      onChange();
      // Opened after the code exists, so the page someone lands on is one
      // they can finish: a browser that opened first would be waiting on a
      // code that had not been asked for yet.
      await Dusk.openSignInPage().catch(() => {});
    } catch (err) {
      setFailure(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  }

  async function stop() {
    await Dusk.cancelSignIn().catch(() => {});
    onChange();
  }

  async function signOut() {
    setBusy(true);
    setFailure(null);
    try {
      await Dusk.signOut();
      onChange();
    } catch (err) {
      setFailure(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  }

  if (!account) {
    return <p className="axi-ink-dim">Checking.</p>;
  }

  const { user, code } = account;

  return (
    <div className="axi-panel axi-stack">
      {code && (
        <div className="axi-well axi-stack">
          <p>Enter this code on GitHub to finish signing in.</p>
          <p className="dusk-code" aria-label={code.userCode.split("").join(" ")}>
            {code.userCode}
          </p>
          <div className="axi-row dusk-actions">
            <button type="button" className="axi-btn" onClick={() => void copy(code.userCode)}>
              <Icon name="copy" />
              Copy code
            </button>
            <button
              type="button"
              className="axi-btn axi-btn--primary"
              onClick={() => void Dusk.openSignInPage().catch(() => {})}
            >
              Open GitHub
            </button>
          </div>
          <div className="axi-row dusk-actions">
            <button type="button" className="axi-btn axi-btn--ghost" onClick={() => void stop()}>
              Cancel
            </button>
          </div>
          <p className="axi-ink-faint">{code.verificationUrl.replace("https://", "")}</p>
        </div>
      )}

      {user && !code && (
        <>
          <div className="axi-row">
            {user.avatarUrl && <img className="dusk-avatar" src={user.avatarUrl} alt="" />}
            <div>
              <strong>{user.login}</strong>
              <p className="axi-ink-dim">Signed in with GitHub</p>
            </div>
          </div>
          <p className="axi-ink-dim">
            This device and the machines signed in to this account pair with each other on their
            own.
          </p>
          {account.machines.length > 0 && (
            <div className="axi-stack dusk-list">
              {account.machines.map((m) => (
                <div className="axi-row" key={m.id}>
                  <span>{m.name}</span>
                  {m.thisMachine && <span className="axi-chip axi-chip--meta">This device</span>}
                </div>
              ))}
            </div>
          )}
          <div className="axi-row dusk-actions">
            <button type="button" className="axi-btn" disabled={busy} onClick={() => void signOut()}>
              {busy ? "Signing out" : "Sign out"}
            </button>
          </div>
        </>
      )}

      {/* A lapsed sign-in looks exactly like your machines not being yours,
          so it gets a notice rather than a dim line. */}
      {account.expired && !code && (
        <div className="axi-notice axi-notice--danger">
          <span className="axi-notice__icon" aria-hidden="true">
            !
          </span>
          <div className="axi-stack">
            <p>{account.expired}</p>
            {/* Signing in as yourself keeps this device's place on the
                account; nobody should have to sign out first. */}
            <div className="axi-row dusk-actions">
              <button
                type="button"
                className="axi-btn axi-btn--primary axi-btn--sm"
                disabled={busy}
                onClick={() => void start()}
              >
                {busy ? "Starting" : "Sign in again"}
              </button>
            </div>
          </div>
        </div>
      )}

      {account.unreadable && !user && (
        <div className="axi-notice axi-notice--danger">
          <span className="axi-notice__icon" aria-hidden="true">
            !
          </span>
          <div className="axi-stack">
            <p>{account.unreadable}</p>
            <div className="axi-row dusk-actions">
              <button type="button" className="axi-btn axi-btn--sm" onClick={onChange}>
                Try again
              </button>
            </div>
          </div>
        </div>
      )}

      {!user && !code && !account.unreadable && (
        <>
          <p>
            Sign in on this device and on your machines, and they will pair with each other without
            a PIN.
          </p>
          {account.available ? (
            <div className="axi-row dusk-actions">
              <button
                type="button"
                className="axi-btn axi-btn--primary"
                disabled={busy}
                onClick={() => void start()}
              >
                {busy ? "Starting" : "Sign in with GitHub"}
              </button>
            </div>
          ) : (
            <p className="axi-ink-dim">Sign-in is not available in this build of Dusk.</p>
          )}
          <p className="axi-ink-faint">
            Dusk asks GitHub only for permission to keep a private list of your machines, which
            holds each one&rsquo;s name and public key.
          </p>
        </>
      )}

      {(failure ?? account.error) && (
        <div className="axi-notice axi-notice--danger">
          <span className="axi-notice__icon" aria-hidden="true">
            !
          </span>
          <p>{failure ?? account.error}</p>
        </div>
      )}
    </div>
  );
}

async function copy(text: string) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    // A copy that will not happen is not worth a notice: the code is on
    // screen in forty-point type and can be typed.
  }
}

function About() {
  const [version, setVersion] = useState<{ version: string; build: string; core: string } | null>(
    null,
  );

  useEffect(() => {
    Dusk.appVersion()
      .then(setVersion)
      .catch(() => {});
  }, []);

  return (
    <div className="axi-panel axi-stack">
      <p>
        <strong>Dusk</strong>
        {version?.version && (
          <span className="axi-ink-dim">
            {" "}
            · version {version.version}
            {version.build && ` (${version.build})`}
          </span>
        )}
      </p>
      <p className="axi-ink-dim">
        Every machine you own in one app. This device connects to them; it cannot be streamed from.
      </p>
      {version?.core && <p className="axi-ink-faint">Core {version.core}</p>}
      <p className="axi-ink-faint">
        Dusk is free software under the GNU General Public License, version 3. Its source is at{" "}
        <a href="https://github.com/darkharasho/dusk">github.com/darkharasho/dusk</a>.
      </p>
      {/* The notices the bundled open-source components require. Tucked
          away, not absent: their licences ask for them to be reachable. */}
      <details>
        <summary className="axi-ink-dim">Open-source licences</summary>
        <p className="axi-ink-faint">
          Dusk streams using moonlight-common-c and parts of Moonlight for iOS, and connects to
          machines running Sunshine — all free software under the GNU General Public License,
          version 3. The versions used, what was changed in them and an offer of their source code
          are in Dusk&rsquo;s repository.
        </p>
        <p className="axi-ink-faint">
          Audio is decoded with Opus (BSD 3-clause, Xiph.Org Foundation) and the stream is
          encrypted with OpenSSL (Apache License 2.0).
        </p>
      </details>
    </div>
  );
}
