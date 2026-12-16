#!/usr/bin/env bash
# Build a flake host on root@proxmox and activate it with deploy-rs. The
# closure is copied from proxmox's store (fastConnection = true). Proxmox's
# nix.conf (Ansible, roles/nixos_container) names cache.nixos.org only.
#
# Optional:
#   FORCE_SWITCH=1    switch even if /run/current-system matches the toplevel
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
# The Debian host's non-login shells don't have Nix on PATH; deploy-rs calls
# `nix` by name.
export PATH=/nix/var/nix/profiles/default/bin:$PATH

HOST="${1:-}"
if [ -z "$HOST" ]; then
  echo "Usage: $0 <hostname>" >&2
  exit 1
fi
if [ "$(uname -n)" != proxmox ]; then
  echo "Run this on root@proxmox, not here (docs/deployments.md)." >&2
  exit 1
fi

# OpenSSH keeps the first value for each -o, so the repo's pin comes first: a
# stale /etc/ssh/ssh_known_hosts (GlobalKnownHostsFile) once produced "REMOTE
# HOST IDENTIFICATION HAS CHANGED" even with UserKnownHostsFile=/dev/null.
# NIX_SSHOPTS is for deploy-rs's nix copy; --ssh-opts replaces the flake's
# sshOpts, so it repeats ControlMaster.
KNOWN_HOSTS="-o UserKnownHostsFile=$ROOT/ssh/fleet_known_hosts -o GlobalKnownHostsFile=$ROOT/ssh/fleet_known_hosts -o StrictHostKeyChecking=yes"
export NIX_SSHOPTS="$KNOWN_HOSTS ${NIX_SSHOPTS:-}"
SSH_OPTS="$KNOWN_HOSTS -o ControlMaster=auto -o ControlPath=~/.ssh/deploy-%C -o ControlPersist=10m"

# deploy-rs activate.nixos is a buildEnv wrapping the toplevel; the running
# system is the toplevel. Compare that, not the activatable path.
toplevel=$(nix eval --raw ".#nixosConfigurations.${HOST}.config.system.build.toplevel")

if [ "${FORCE_SWITCH:-}" != 1 ]; then
  # shellcheck disable=SC2086 # NIX_SSHOPTS is a string of ssh flags
  current=$(ssh $NIX_SSHOPTS "root@${HOST}" readlink /run/current-system || true)
  if [ "$current" = "$toplevel" ]; then
    echo "Skipping $HOST (already running $toplevel)"
    exit 0
  fi
fi

echo "========================================="
echo "Deploying $HOST with deploy-rs"
echo "========================================="

# --skip-checks: deploy-rs otherwise runs `nix flake check`, which builds
# every check; `make lint` is the --no-build eval. --confirm-timeout 300: the
# default 30s is shorter than a switch that stops Postgres or similar, and
# deploy-rs then rolls back.
exec nix develop -c deploy \
  --skip-checks \
  --confirm-timeout 300 \
  --targets ".#${HOST}" \
  --debug-logs \
  --ssh-opts "$SSH_OPTS"
