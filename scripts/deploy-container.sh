#!/usr/bin/env bash
# Build the NixOS container `proxmox` and switch to it. Runs on the Proxmox
# host, which has the Nix store the container shares.
#
#   ./scripts/deploy-container.sh            build, then switch (or start)
#   ./scripts/deploy-container.sh rollback   switch back one generation
set -euo pipefail
cd "$(dirname "$0")/.."
# Non-login shells on the Debian host don't have Nix on PATH.
export PATH=/nix/var/nix/profiles/default/bin:$PATH

profile=/nix/var/nix/profiles/per-container/proxmox/system

if [ "${1:-}" = rollback ]; then
  nix-env -p "$profile" --rollback
else
  system=$(nix build --no-link --print-out-paths .#nixosConfigurations.proxmox.config.system.build.toplevel)
  nix-env -p "$profile" --set "$system"
  # Older generations pin their closures in the host's store.
  nix-env -p "$profile" --delete-generations +10
fi

if machinectl status proxmox >/dev/null 2>&1; then
  systemd-run -M proxmox --wait --pipe --quiet \
    /nix/var/nix/profiles/system/bin/switch-to-configuration switch
else
  systemctl start systemd-nspawn@proxmox
fi

# switch-to-configuration succeeds even when a unit fails right after it
# (Vikunja, 2026-12-08). Give restarts time, then report what is left.
sleep 30
bad=$(systemctl -M proxmox list-units --plain --no-legend --state=failed,auto-restart | awk '{print $1}')
if [ -n "$bad" ]; then
  echo "Failed or restarting in the container after the switch:" >&2
  echo "$bad" >&2
  exit 1
fi
