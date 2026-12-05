#!/usr/bin/env bash
# Pending apt updates on the hypervisor and the GitLab guest: the runbook's
# "Check first" loop. The proxmox container is NixOS (nix flake update). Read-only apart from `apt-get update` (cache refresh).
#
#   ./scripts/updates-status.sh
#
# Exits non-zero when a host cannot be reached, so an unreachable host is not
# read as "nothing pending". docs/runbooks/updates.md.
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

unreachable=""
for host in "$PROXMOX_HOST" $GUEST_HOSTS; do
	echo "== $host"
	if ! rsh "$host" "$probe"; then
		echo "UNREACHABLE: $host" >&2
		unreachable="$unreachable $host"
		continue
	fi
	if [ "$host" = "$PROXMOX_HOST" ]; then
		rsh "$host" "pveversion; echo 'newest installed kernel:'; ls -1 /lib/modules | sort -V | tail -1" || true
	fi
done

if [ -n "$unreachable" ]; then
	die "unreachable:$unreachable"
fi
