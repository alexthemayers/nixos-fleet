#!/usr/bin/env bash
# Monthly apt window for one Debian guest: snapshot, apt-get upgrade, reboot
# inside the guest when asked, then the runbook's verify table.
#
#   ./scripts/updates-guest.sh <guest>
#
# Order: proxmox-applications-debian (109), proxmox-gitlab-debian (110),
# proxmox-dev (112), proxmox-observability-debian (111). One guest at a time.
# Halts on the first failed step: no rollback, no next guest.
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
# The VMID keeps two guests updated on the same day from sharing one
# dataset snapshot. Raw disks have no qm snapshot.
snap="pre-update-${vmid}-$(date +%F)"

echo "== $host (VM $vmid)"

# gitlab-ce must stay held: a plain upgrade would migrate the shared database
# and the old package cannot undo it. Check before apt touches anything.
if [ "$vmid" = 110 ]; then
	holds=$(rsh "$host" "apt-mark showhold")
	printf '%s\n' "$holds" | grep -Fx gitlab-ce >/dev/null ||
		die "gitlab-ce is not held on $host; refusing to run apt (docs/runbooks/updates.md, GitLab)"
fi

take_snapshot "$vmid" "$snap"

# Stop the runner so no new job starts. systemctl stop waits for running
# jobs. On any failure below it stays stopped: that is the halt state.
if [ "$vmid" = 112 ]; then
	rsh "$host" "systemctl stop gitlab-runner"
	echo "gitlab-runner stopped"
fi

ts_before=$(tailscaled_invocation "$host")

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
	# After a reboot the normal boot ordering applies. Without one, a tailscale
	# upgrade restarted tailscaled under the NFS mounts that require it.
	ts_after=$(tailscaled_invocation "$host")
	if [ "$ts_before" != "$ts_after" ] && has_tailscaled_mounts "$host"; then
		echo "tailscaled restarted under NFS mounts on $host; settling"
		settle_after_tailscaled "$host" ||
			die "could not settle $host after the tailscaled restart. Halted: no rollback, no next guest. Snapshot: $snap"
	fi
fi

if [ "$vmid" = 112 ]; then
	rsh "$host" "systemctl start gitlab-runner"
	echo "gitlab-runner started"
fi

verify_guest "$host" || die "verify failed on $host. Halted: no rollback, no next guest. Snapshot: $snap"

echo "OK: $host updated. Check HostRebootRequired is clear. Snapshot $snap stays one week (make updates-snapshots CMD=prune)."
