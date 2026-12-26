#!/usr/bin/env bash
#
# Run Dusk's kscreen-doctor driver against a real KDE Wayland compositor.
#
# `check-windows.sh` beside this compiles code it cannot run. This is the
# opposite: it runs the real thing on a real compositor, because everything
# `host::kscreen` does is a conversation with `kscreen-doctor` and none of it
# can be checked by compiling. Three of its behaviours were only discovered
# this way — see that module's notes.
#
# It builds `src/host/kscreen.rs` *unmodified*. That file has no crate
# dependencies for exactly this reason, so it needs no Tauri, no webkit and
# no GTK on the host — which matters, because an immutable distribution like
# Bazzite cannot install those without an `rpm-ostree` round trip and a
# reboot.
#
# Usage:
#   scripts/check-kscreen.sh <ssh-host> [width height]
#
# With a size, it also enables the virtual output, gives it a mode that
# shape, reads back what the compositor settled on, and parks the output
# again. Without one it only lists outputs, which changes nothing.
#
# Needs on the far end: cargo, kscreen-doctor, a KDE Wayland session, and a
# virtual display module already loaded (`sudo modprobe vkms`). Loading it is
# deliberately not done here — that is `virtual_output::load_module`'s job,
# through polkit, and a script that silently takes root is a script nobody
# should run.
set -euo pipefail

HOST="${1:?usage: check-kscreen.sh <ssh-host> [width height]}"
WIDTH="${2:-}"
HEIGHT="${3:-}"

HERE="$(cd "$(dirname "$0")/.." && pwd)"
DRIVER="$HERE/src-tauri/src/host/kscreen.rs"
REMOTE="dusk-kscreen-live"

[[ -f "$DRIVER" ]] || { echo "no driver at $DRIVER" >&2; exit 1; }

echo "==> Staging $REMOTE on $HOST"
ssh "$HOST" "mkdir -p ~/$REMOTE/src"
scp -q "$DRIVER" "$HOST:~/$REMOTE/src/kscreen.rs"

ssh "$HOST" "cat > ~/$REMOTE/Cargo.toml" <<'EOF'
[package]
name = "kscreen-live"
version = "0.0.0"
edition = "2021"

[[bin]]
name = "kscreen-live"
path = "src/main.rs"
EOF

ssh "$HOST" "cat > ~/$REMOTE/src/main.rs" <<'EOF'
// Dusk's own driver, compiled unmodified beside this.
#[path = "kscreen.rs"]
mod kscreen;

fn main() {
    let want: Vec<u32> = std::env::args().skip(1).filter_map(|a| a.parse().ok()).collect();

    match kscreen::outputs() {
        Ok(list) => {
            for o in &list {
                println!(
                    "output {} {} enabled={} current={:?} custom={}",
                    o.id, o.name, o.enabled, o.current, o.custom_modes
                );
            }
        }
        Err(e) => {
            eprintln!("outputs failed: {e}");
            std::process::exit(1);
        }
    }

    if want.len() != 2 {
        return;
    }
    // Parked again at the end whatever happens in between: leaving a blank
    // output enabled is something the person at the host has to tidy up.
    let run = (|| -> Result<(u32, u32), String> {
        kscreen::enable_output()?;
        kscreen::offer((want[0], want[1]))
    })();
    let parked = kscreen::disable_output();

    match run {
        Ok(got) => println!("asked {:?}, got {:?}", (want[0], want[1]), got),
        Err(e) => {
            eprintln!("failed: {e}");
            if let Err(e) = parked {
                eprintln!("and could not park the output: {e}");
            }
            std::process::exit(1);
        }
    }
    if let Err(e) = parked {
        eprintln!("could not park the output: {e}");
        std::process::exit(1);
    }
}
EOF

echo "==> Building on $HOST"
ssh "$HOST" "cd ~/$REMOTE && ~/.cargo/bin/cargo build --release 2>&1 | tail -2"

echo "==> Running"
# The session's own environment: an SSH login carries neither, and without
# them kscreen-doctor finds no compositor. The driver defaults them too, but
# passing them here checks the driver rather than the defaulting.
ssh "$HOST" "export XDG_RUNTIME_DIR=/run/user/\$(id -u) WAYLAND_DISPLAY=wayland-1; \
  ~/$REMOTE/target/release/kscreen-live $WIDTH $HEIGHT"
