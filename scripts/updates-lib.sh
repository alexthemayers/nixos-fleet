# shellcheck shell=bash
# Shared helpers for scripts/updates-*.sh. Sourced, never executed.
# Procedure and gates: docs/runbooks/updates.md.
#
# Everything here runs from the operator machine over SSH. Bash 3.2 safe
# (no mapfile, no associative arrays) so it also runs under Darwin /bin/bash.

PROXMOX_HOST="${PROXMOX_HOST:-proxmox}"
OBS_HOST=proxmox-observability-debian
UPDATES_SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)

# Runbook order: 109, 110, 112, 111. 111 goes last so Prometheus and Grafana
# can watch the others restart.
# shellcheck disable=SC2034  # read by the scripts that source this file
GUEST_HOSTS="proxmox-applications-debian proxmox-gitlab-debian proxmox-dev proxmox-observability-debian"

die() {
	echo "ERROR: $*" >&2
	exit 1
}

# rsh <host> <command...>: run a command as root on a fleet host. ssh -n keeps
# ssh from reading the caller's stdin, which would eat the rest of a
# `while read` loop.
rsh() {
	local host=$1
	shift
	ssh -n "${UPDATES_SSH_OPTS[@]}" "root@$host" "$@"
}

# rsh_stdin <host> <command...>: same, but the command reads our stdin.
rsh_stdin() {
	local host=$1
	shift
	# shellcheck disable=SC2029 # the remote shell runs the joined command; expanding here is the point
	ssh "${UPDATES_SSH_OPTS[@]}" "root@$host" "$@"
}

# guest_vmid <guest>: VMID for a Debian guest. proxmox-dev answers for VM 112;
# its inventory key proxmox-dev-debian is accepted too.
guest_vmid() {
	case "$1" in
	proxmox-applications-debian) echo 109 ;;
	proxmox-gitlab-debian) echo 110 ;;
	proxmox-observability-debian) echo 111 ;;
	proxmox-dev | proxmox-dev-debian) echo 112 ;;
	*) return 1 ;;
	esac
}

# cap <seconds>: a timeout, lowered by UPDATES_TIMEOUT_MAX (used by tests).
cap() {
	local t=$1
	if [ -n "${UPDATES_TIMEOUT_MAX:-}" ] && [ "$UPDATES_TIMEOUT_MAX" -lt "$t" ]; then
		t=$UPDATES_TIMEOUT_MAX
	fi
	echo "$t"
}

# poll <timeout_s> <label> <command...>: retry until the command succeeds.
# A bounded probe with a deadline, never an open-ended loop.
poll() {
	local timeout=$1 label=$2 deadline
	shift 2
	deadline=$(($(date +%s) + timeout))
	until "$@" >/dev/null 2>&1; do
		if [ "$(date +%s)" -ge "$deadline" ]; then
			echo "TIMEOUT after ${timeout}s: $label" >&2
			return 1
		fi
		sleep "${UPDATES_POLL_INTERVAL:-5}"
	done
	echo "ok: $label"
}

# http_is <host> <url> <code>: curl from the guest itself.
http_is() {
	local code
	code=$(rsh "$1" "curl -s -o /dev/null -w '%{http_code}' --max-time 10 '$2'") || return 1
	[ "$code" = "$3" ]
}

# wait_http <host> <url> <code> <timeout_s>
wait_http() {
	poll "$(cap "$4")" "$1 $2 -> $3" http_is "$1" "$2" "$3"
}

# public_http <url> <code>: curl from the operator machine.
public_http() {
	local code
	code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$1") || return 1
	[ "$code" = "$2" ]
}

boot_id() {
	rsh "$1" "cat /proc/sys/kernel/random/boot_id"
}

# boot_changed <host> <old_boot_id>: true once the host answers with a new
# boot id, so a host that has not started shutting down yet does not pass.
boot_changed() {
	local now
	now=$(boot_id "$1" 2>/dev/null) || return 1
	[ -n "$now" ] && [ "$now" != "$2" ]
}

# tailscaled_invocation <host>: changes whenever tailscaled restarts (a
# tailscale package upgrade does that).
tailscaled_invocation() {
	rsh "$1" "systemctl show tailscaled -p InvocationID --value"
}

# has_tailscaled_mounts <host>: NFS mounts that require tailscaled.service.
# Only VM 109 has them.
has_tailscaled_mounts() {
	rsh "$1" "grep -q 'x-systemd.requires=tailscaled' /etc/fstab"
}

magicdns_resolves() {
	rsh "$1" "getent hosts truenas-scale"
}

# settle_after_tailscaled <host>: recover from a tailscaled restart.
#
# Restarting tailscaled stops every NFS mount that requires it, and the units
# that need those mounts. systemd retries the mounts at once, before MagicDNS
# is back ("Failed to resolve server truenas-scale"), the mounts fail, and
# their dependents stay down (VM 109, 2026-11-08: Jellyfin, Immich, Paperless,
# Actual, the *arr stack for 13 minutes). When every unit of a rootless Podman
# user stops together, its pause process dies but libpod's `alive` marker stays
# behind, and every start then fails with "invalid internal status". So:
# wait for MagicDNS, clear a marker only for a uid with no processes left,
# clear failed state, start what a boot would start.
settle_after_tailscaled() {
	local host=$1
	poll "$(cap 180)" "$host resolves truenas-scale (MagicDNS)" magicdns_resolves "$host" || return 1
	rsh_stdin "$host" "bash -s" <<'REMOTE'
set -eu
for dir in /run/user/*/libpod/tmp; do
  [ -f "$dir/alive" ] || continue
  uid=${dir#/run/user/}
  uid=${uid%%/*}
  if ! pgrep -u "$uid" >/dev/null 2>&1; then
    rm -f "$dir/alive" "$dir/alive.lck"
    echo "cleared stale podman marker for uid $uid"
  fi
done
systemctl reset-failed
systemctl start multi-user.target
REMOTE
}

# Guest roots 109–112 are raw files on NFS, which Proxmox cannot snapshot.
# The rollback point is a ZFS snapshot of this dataset. VM 100 stays on
# local-lvm and still uses `qm snapshot`.
ROOT_DATASET="ssd/proxmox/storage-pool"

nfs_root_vm() {
	case "$1" in
	109 | 110 | 111 | 112) return 0 ;;
	*) return 1 ;;
	esac
}

# snapshot_names <vmid>: qm snapshot names, one per line, without "current".
# `qm listsnapshot` prints a tree:
#   `-> pre-update-2026-11-08   2026-11-08 03:00:00   description
snapshot_names() {
	rsh "$PROXMOX_HOST" "qm listsnapshot $1" |
		sed -E 's/^[[:space:]`|>-]*//' |
		awk 'NF && $1 != "current" { print $1 }'
}

# dataset_snapshot_names: short names of snapshots on ROOT_DATASET.
# Prints nothing when the dataset has no snapshots. Empty guest-agent
# output is a failure: qm guest exec always prints JSON.
dataset_snapshot_names() {
	local raw
	raw=$(rsh "$PROXMOX_HOST" "qm guest exec 100 -- /usr/sbin/zfs list -H -t snapshot -o name -r $ROOT_DATASET") || return 2
	printf '%s' "$raw" | python3 -c '
import json, sys
raw = sys.stdin.read()
if not raw.strip():
    sys.exit(2)
try:
    data = json.loads(raw)
except json.JSONDecodeError:
    sys.exit(2)
if data.get("exitcode") != 0:
    sys.exit(data.get("exitcode") or 1)
prefix = "ssd/proxmox/storage-pool@"
for line in (data.get("out-data") or "").splitlines():
    if line.startswith(prefix):
        print(line[len(prefix):])
'
}

# guest_zfs snapshot|destroy <name>: one dataset snapshot, via VM 100.
# /usr/sbin/zfs is the path the guest agent can run without a login shell.
# Empty stdout is a failure.
guest_zfs() {
	local action=$1 name=$2 raw
	raw=$(rsh "$PROXMOX_HOST" "qm guest exec 100 -- /usr/sbin/zfs $action $ROOT_DATASET@$name") || return 1
	if [ -z "$raw" ]; then
		return 1
	fi
	printf '%s' "$raw" | python3 -c '
import json, sys
raw = sys.stdin.read()
if not raw.strip():
    sys.exit(1)
try:
    data = json.loads(raw)
except json.JSONDecodeError:
    sys.exit(1)
sys.exit(0 if data.get("exitcode") == 0 else 1)
'
}

has_snapshot() {
	local names
	if nfs_root_vm "$1"; then
		names=$(dataset_snapshot_names) || return 2
	else
		names=$(snapshot_names "$1") || return 2
	fi
	# No -q: an early grep exit would SIGPIPE the writer and trip pipefail.
	printf '%s\n' "$names" | grep -Fx -- "$2" >/dev/null
}

# take_snapshot <vmid> <name>: idempotent, so a re-run on the same day does
# not fail on "snapshot already exists". For 109–112 the name is the ZFS
# snapshot. One hypervisor-window name covers every guest root.
take_snapshot() {
	local rc=0
	has_snapshot "$1" "$2" || rc=$?
	case "$rc" in
	0) echo "snapshot $2 already exists on VM $1" ;;
	1)
		if nfs_root_vm "$1"; then
			guest_zfs snapshot "$2" || die "could not snapshot $ROOT_DATASET@$2 for VM $1"
			echo "dataset snapshot $2 taken for VM $1"
		else
			rsh "$PROXMOX_HOST" "qm snapshot $1 $2"
			echo "snapshot $2 taken on VM $1"
		fi
		;;
	*) die "could not list snapshots of VM $1" ;;
	esac
}

# prom_up <host>: up{host="<host>"} is 1 in Prometheus (queried on VM 111).
prom_up() {
	local out
	out=$(rsh "$OBS_HOST" "curl -s --max-time 10 --data-urlencode 'query=min(up{host=\"$1\"})' localhost:9090/api/v1/query") || return 1
	case "$out" in
	*'"1"]'*) return 0 ;;
	*) return 1 ;;
	esac
}

# no_failed_units <host>: systemctl --failed is empty.
no_failed_units() {
	local failed
	failed=$(rsh "$1" "systemctl --failed --no-legend") || return 1
	[ -z "$failed" ]
}

# verify_guest <guest>: the runbook's per-guest table. Returns non-zero on the
# first failed check; callers halt (no rollback, no next host).
verify_guest() {
	local host=$1 vmid
	vmid=$(guest_vmid "$host") || die "unknown guest: $host"
	echo "== verify $host (VM $vmid)"
	case "$vmid" in
	109)
		wait_http "$host" http://localhost:9000/health/ready 200 300 || return 1
		poll "$(cap 300)" "jellyfin web 200" public_http https://jellyfin.alexmayers.co.za/web/ 200 || return 1
		;;
	110)
		# 502 for about 60 s after boot.
		wait_http "$host" http://localhost:8080/-/readiness 200 300 || return 1
		;;
	111)
		# Loki is 503 for up to 3 minutes after boot.
		wait_http "$host" http://localhost:9090/-/ready 200 300 || return 1
		wait_http "$host" http://localhost:3100/ready 200 300 || return 1
		wait_http "$host" http://localhost:3000/api/health 200 300 || return 1
		;;
	112)
		rsh "$host" "nix --version" || return 1
		poll "$(cap 120)" "$host gitlab-runner active" rsh "$host" "systemctl is-active --quiet gitlab-runner" || return 1
		;;
	esac
	poll "$(cap 120)" "$host no failed units" no_failed_units "$host" || return 1
	poll "$(cap 180)" "up{host=\"$host\"} = 1" prom_up "$host" || return 1
}
