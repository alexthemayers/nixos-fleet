#!/usr/bin/env bash
# Grow the root partition and ext4 filesystem to fill the block device.
# Idempotent. Exit 0 with "changed" on stdout when something grew; otherwise quiet.
set -euo pipefail

root_src=$(findmnt -n -o SOURCE /)
root_src=$(readlink -f "$root_src")
pkname=$(lsblk -dn -o PKNAME "$root_src")
root_name=$(lsblk -dn -o NAME "$root_src")
partn=""
if [[ -r "/sys/class/block/${root_name}/partition" ]]; then
  partn=$(<"/sys/class/block/${root_name}/partition")
fi

if [[ -z "$pkname" || -z "$partn" || -z "$root_name" ]]; then
  echo "grow-root: could not resolve disk/partition for $root_src (pk=$pkname part=$partn name=$root_name)" >&2
  exit 1
fi

disk="/dev/${pkname}"

# Root must be the last partition by start sector (Debian cloud GPT layout).
# Skip the disk row itself (no START).
last_name=$(lsblk -lnb -o NAME,START -x START "$disk" | awk 'NF == 2 { name=$1 } END { print name }')
if [[ "$last_name" != "$root_name" ]]; then
  echo "grow-root: root $root_name is not the last partition on $disk (last=$last_name)" >&2
  exit 1
fi

changed=0

# Online virtio/SCSI often needs an explicit rescan after qm resize.
if [[ -w "/sys/block/${pkname}/device/rescan" ]]; then
  echo 1 >"/sys/block/${pkname}/device/rescan" || true
  sleep 1
fi

# growpart: 0 = grew, 1 = NOCHANGE, other = error
set +e
grow_out=$(growpart "$disk" "$partn" 2>&1)
grow_rc=$?
set -e
case "$grow_rc" in
0)
  changed=1
  ;;
1)
  ;;
*)
  echo "grow-root: growpart failed ($grow_rc): $grow_out" >&2
  exit "$grow_rc"
  ;;
esac

# Compare filesystem size to the partition; resize2fs is a no-op when equal.
part_bytes=$(blockdev --getsize64 "$root_src")
fs_bytes=$(findmnt -n -b -o SIZE /)
if ((fs_bytes < part_bytes)); then
  resize2fs "$root_src" >/dev/null
  changed=1
fi

if ((changed)); then
  echo changed
fi
