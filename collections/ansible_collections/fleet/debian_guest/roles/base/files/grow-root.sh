#!/usr/bin/env bash
# Grow the root partition and ext4 filesystem to fill the block device.
# Idempotent. Exit 0 with "changed" on stdout when something grew; otherwise quiet.
#
# Assumptions, each refused with exit 1 before anything changes:
#   - the root filesystem is ext4 (resize2fs)
#   - root is the last partition on its disk (growpart can only extend into
#     the free space after it; the Debian cloud GPT layout)
# Another layout needs its own tool; do not loosen these checks.
# GROW_ROOT_SYSFS exists for scripts/test_grow_root.py; leave it unset.
set -euo pipefail

sysfs="${GROW_ROOT_SYSFS:-/sys}"

root_fstype=$(findmnt -n -o FSTYPE /)
if [[ "$root_fstype" != "ext4" ]]; then
  echo "grow-root: root filesystem is $root_fstype, not ext4; refusing to touch the partition" >&2
  exit 1
fi

root_src=$(findmnt -n -o SOURCE /)
root_src=$(readlink -f "$root_src")
pkname=$(lsblk -dn -o PKNAME "$root_src")
root_name=$(lsblk -dn -o NAME "$root_src")
partn=""
if [[ -r "${sysfs}/class/block/${root_name}/partition" ]]; then
  partn=$(<"${sysfs}/class/block/${root_name}/partition")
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
if [[ -w "${sysfs}/block/${pkname}/device/rescan" ]]; then
  echo 1 >"${sysfs}/block/${pkname}/device/rescan" || true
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

# Compare the ext4 size to the partition. Not `findmnt -o SIZE`: that is usable
# bytes, which exclude metadata, so it is always below the partition and would
# report "changed" on every run. The partition may end part-way through a
# block, so a remainder smaller than one block is not a shortfall.
part_bytes=$(blockdev --getsize64 "$root_src")
geometry=$(tune2fs -l "$root_src")
fs_blocks=$(awk -F: '/^Block count:/ { gsub(/[ \t]/, "", $2); print $2 }' <<<"$geometry")
block_size=$(awk -F: '/^Block size:/ { gsub(/[ \t]/, "", $2); print $2 }' <<<"$geometry")
if ! [[ "$fs_blocks" =~ ^[0-9]+$ && "$block_size" =~ ^[0-9]+$ && "$block_size" -gt 0 ]]; then
  echo "grow-root: could not read the ext4 block count and size of $root_src" >&2
  exit 1
fi
fs_bytes=$((fs_blocks * block_size))
if ((part_bytes - fs_bytes >= block_size)); then
  resize2fs "$root_src" >/dev/null
  changed=1
fi

if ((changed)); then
  echo changed
fi
