#!/usr/bin/env bash
# Monthly apt window for the GitLab guest: snapshot, apt-get upgrade, reboot
# inside the guest when asked, then the runbook's checks.
#
#   ./scripts/updates-guest.sh proxmox-gitlab-debian
#
# Halts on the first failed step: no rollback.
#
# Never `qm reboot`: it can hang and leave a lock (VM 110, 2026-11-04). The
# reboot is `systemctl reboot` inside the guest.
# docs/runbooks/updates.md.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/updates-lib.sh
. scripts/updates-lib.sh

if [ "$#" -ne 1 ]; then
	echo "usage: $0 <guest>   (one of: $GUEST_HOSTS)" >&2
	exit 64
fi

host=$1
vmid=$(guest_vmid "$host") || {
	echo "unknown guest: $host (one of: $GUEST_HOSTS)" >&2
	exit 64
}
# Raw disks have no qm snapshot; this names the dataset snapshot.
snap="pre-update-${vmid}-$(date +%F)"

echo "== $host (VM $vmid)"

# gitlab-ce must stay held: a plain upgrade would migrate the shared database
# and the old package cannot undo it. Check before apt touches anything.
holds=$(rsh "$host" "apt-mark showhold")
printf '%s\n' "$holds" | grep -Fx gitlab-ce >/dev/null ||
	die "gitlab-ce is not held on $host; refusing to run apt (docs/runbooks/updates.md, GitLab)"

take_snapshot "$vmid" "$snap"

rsh "$host" "export DEBIAN_FRONTEND=noninteractive; apt-get update -q && apt-get -y -q -o Dpkg::Options::=--force-confold upgrade"

if rsh "$host" "test -f /var/run/reboot-required"; then
	echo "reboot required; rebooting inside the guest"
	before=$(boot_id "$host")
	# ssh drops while the guest goes down; that is expected.
	rsh "$host" "systemctl reboot" || true
	poll "$(cap 900)" "$host back with a new boot id" boot_changed "$host" "$before" ||
		die "$host did not come back after the reboot"
else
	echo "no reboot required"
fi

verify_guest "$host" || die "verify failed on $host. Halted: no rollback. Snapshot: $snap"

echo "OK: $host updated. Check HostRebootRequired is clear. Snapshot $snap stays one week (make updates-snapshots CMD=prune)."
