#!/usr/bin/env bash
# List or prune the pre-update snapshots the update windows take.
#
#   ./scripts/updates-snapshots.sh list
#   ./scripts/updates-snapshots.sh prune
#
# `prune` deletes only snapshots named pre-update-* that end in a date and are
# more than 7 days old. VM 100 still uses qm snapshots. VMs 109 to 112 are
# raw files, so their pre-update points are ZFS snapshots of
# ssd/proxmox/storage-pool, listed once. Any other snapshot is left alone.
# UPDATES_TODAY=YYYY-MM-DD overrides today (tests).
# docs/runbooks/updates.md.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/updates-lib.sh
. scripts/updates-lib.sh

VMIDS="100"
KEEP_DAYS=7

usage() {
	echo "usage: $0 list | prune" >&2
	exit 64
}

[ "$#" -eq 1 ] || usage
cmd=$1
[ "$cmd" = list ] || [ "$cmd" = prune ] || usage

# date_minus_days <YYYY-MM-DD> <n>: GNU date, then BSD date.
date_minus_days() {
	date -d "$1 - $2 days" +%F 2>/dev/null ||
		date -j -v-"$2"d -f %F "$1" +%F
}

# is_prunable <name> <cutoff>: pre-update-*, trailing date, older than cutoff.
is_prunable() {
	local name=$1 cutoff=$2 stamp
	case "$name" in
	pre-update-*) ;;
	*) return 1 ;;
	esac
	# No trailing YYYY-MM-DD means no age, so it is never pruned.
	stamp=$(printf '%s' "$name" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}$') || return 1
	[[ "$stamp" < "$cutoff" ]]
}

today=${UPDATES_TODAY:-$(date +%F)}
cutoff=$(date_minus_days "$today" "$KEEP_DAYS")

found=0
pruned=0
for vmid in $VMIDS; do
	names=$(snapshot_names "$vmid") || die "could not list snapshots of VM $vmid"
	while IFS= read -r name; do
		[ -n "$name" ] || continue
		case "$name" in
		pre-update-*) ;;
		*) continue ;;
		esac
		found=$((found + 1))
		if [ "$cmd" = list ]; then
			echo "VM $vmid  $name"
		elif is_prunable "$name" "$cutoff"; then
			rsh "$PROXMOX_HOST" "qm delsnapshot $vmid $name"
			echo "deleted $name on VM $vmid"
			pruned=$((pruned + 1))
		else
			echo "kept $name on VM $vmid"
		fi
	done <<EOF
$names
EOF
done

names=$(dataset_snapshot_names) || die "could not list snapshots of $ROOT_DATASET"
while IFS= read -r name; do
	[ -n "$name" ] || continue
	case "$name" in
	pre-update-*) ;;
	*) continue ;;
	esac
	found=$((found + 1))
	if [ "$cmd" = list ]; then
		echo "storage-pool  $name"
	elif is_prunable "$name" "$cutoff"; then
		guest_zfs destroy "$name" || die "could not delete $ROOT_DATASET@$name"
		echo "deleted $name on $ROOT_DATASET"
		pruned=$((pruned + 1))
	else
		echo "kept $name on $ROOT_DATASET"
	fi
done <<EOF
$names
EOF

if [ "$cmd" = list ]; then
	echo "$found pre-update snapshot(s)"
else
	echo "pruned $pruned of $found pre-update snapshot(s) older than $cutoff"
fi
