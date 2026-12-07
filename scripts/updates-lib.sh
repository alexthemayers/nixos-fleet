# shellcheck shell=bash
# Shared helpers for scripts/updates-*.sh. Sourced, never executed.
# Procedure and gates: docs/runbooks/updates.md.
#
# Everything here runs from the operator machine over SSH. Bash 3.2 safe
# (no mapfile, no associative arrays) so it also runs under Darwin /bin/bash.

PROXMOX_HOST="${PROXMOX_HOST:-proxmox}"
UPDATES_SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)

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
