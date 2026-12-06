# shellcheck shell=bash
# Shared helpers for scripts/updates-*.sh. Sourced, never executed.
# Procedure and gates: docs/runbooks/updates.md.
#
# Everything here runs from the operator machine over SSH. Bash 3.2 safe
# (no mapfile, no associative arrays) so it also runs under Darwin /bin/bash.

PROXMOX_HOST="${PROXMOX_HOST:-proxmox}"
UPDATES_SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)

# The only Debian guest left. The proxmox container (NixOS, on the host's
# network) runs Prometheus, so queries go to the host.
# shellcheck disable=SC2034  # read by the scripts that source this file
GUEST_HOSTS="proxmox-gitlab-debian"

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

# guest_vmid <guest>: VMID for a Debian guest.
guest_vmid() {
	case "$1" in
	proxmox-gitlab-debian) echo 110 ;;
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

# VM 110's root is a raw file (storage ssd-images), which Proxmox cannot
# snapshot. The rollback point is a ZFS snapshot of this dataset on the host.
ROOT_DATASET="ssd/proxmox/storage-pool"

# dataset_snapshot_names: short names of snapshots on ROOT_DATASET.
dataset_snapshot_names() {
	local raw
	raw=$(rsh "$PROXMOX_HOST" "zfs list -H -t snapshot -o name -r $ROOT_DATASET") || return 2
	printf '%s\n' "$raw" | sed -n "s|^$ROOT_DATASET@||p"
}

# host_zfs snapshot|destroy <name>: one snapshot of ROOT_DATASET.
host_zfs() {
	rsh "$PROXMOX_HOST" "zfs $1 $ROOT_DATASET@$2"
}

# has_snapshot <name>: 0 yes, 1 no, 2 could not list.
has_snapshot() {
	local names
	names=$(dataset_snapshot_names) || return 2
	# No -q: an early grep exit would SIGPIPE the writer and trip pipefail.
	printf '%s\n' "$names" | grep -Fx -- "$1" >/dev/null
}

# take_snapshot <name>: idempotent, so a re-run on the same day does not fail
# on "snapshot already exists".
take_snapshot() {
	local rc=0
	has_snapshot "$1" || rc=$?
	case "$rc" in
	0) echo "snapshot $ROOT_DATASET@$1 already exists" ;;
	1)
		host_zfs snapshot "$1" || die "could not snapshot $ROOT_DATASET@$1"
		echo "snapshot $ROOT_DATASET@$1 taken"
		;;
	*) die "could not list snapshots of $ROOT_DATASET" ;;
	esac
}

# prom_up <host>: up{host="<host>"} is 1 in Prometheus (in the container).
prom_up() {
	local out
	out=$(rsh "$PROXMOX_HOST" "curl -s --max-time 10 --data-urlencode 'query=min(up{host=\"$1\"})' localhost:9090/api/v1/query") || return 1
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

# verify_guest <guest>: the runbook's checks for VM 110. Returns non-zero on
# the first failure; callers halt (no rollback, no next host).
verify_guest() {
	local host=$1
	guest_vmid "$host" >/dev/null || die "unknown guest: $host"
	echo "== verify $host"
	# 502 for about 60 s after boot.
	wait_http "$host" http://localhost:8080/-/readiness 200 300 || return 1
	poll "$(cap 120)" "$host no failed units" no_failed_units "$host" || return 1
	poll "$(cap 180)" "up{host=\"$host\"} = 1" prom_up "$host" || return 1
}

# container_ok: the proxmox container runs and has no failed units.
container_failed_units() {
	rsh "$PROXMOX_HOST" "systemd-run -M proxmox --wait --pipe --quiet /run/current-system/sw/bin/systemctl --failed --no-legend"
}

container_ok() {
	local failed
	rsh "$PROXMOX_HOST" "systemctl is-active --quiet systemd-nspawn@proxmox" || return 1
	failed=$(container_failed_units) || return 1
	[ -z "$failed" ]
}
