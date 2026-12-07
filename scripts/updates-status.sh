#!/usr/bin/env bash
# Pending apt updates on the hypervisor: the runbook's
# "Check first" loop. The proxmox container is NixOS (nix flake update). Read-only apart from `apt-get update` (cache refresh).
#
#   ./scripts/updates-status.sh
#
# Exits non-zero when the host cannot be reached, so that is not read as
# "nothing pending". docs/runbooks/updates.md.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/updates-lib.sh
. scripts/updates-lib.sh

if [ "$#" -ne 0 ]; then
	echo "usage: $0" >&2
	exit 64
fi

# Same command as the runbook; `grep -v` exits 1 on an empty list, which is
# the good case, so it must not end the run.
probe='apt-get update -qq; apt list --upgradable 2>/dev/null | grep -v Listing || true;
	test -f /var/run/reboot-required && echo REBOOT-REQUIRED || true;
	uname -r; apt-mark showhold'

host=$PROXMOX_HOST
echo "== $host"
rsh "$host" "$probe" || die "unreachable: $host"
rsh "$host" "pveversion; echo 'newest installed kernel:'; ls -1 /lib/modules | sort -V | tail -1" || true
