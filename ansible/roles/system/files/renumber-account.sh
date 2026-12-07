#!/bin/bash
# Usage: renumber-account.sh user|group NAME ID
#
# Moves a host account (a user moves with its same-name group) to ID and
# re-owns its files. Prints "absent", "ok" or "renumbered".
#
# Only the host's own files are touched: the ZFS pools, the container and the
# container's bind sources hold files of container accounts that may carry
# the very number being moved off.
set -euo pipefail

kind=$1 name=$2 new=$3

gid_of() { getent group "$1" | cut -d: -f3; }

if [ "$kind" = user ]; then
  old_uid=$(id -u "$name" 2>/dev/null) || { echo absent; exit 0; }
else
  old_uid=""
fi
old_gid=$(gid_of "$name")
if [ -z "$old_gid" ] && [ -z "$old_uid" ]; then
  echo absent
  exit 0
fi

uid_done=true gid_done=true
[ -n "$old_uid" ] && [ "$old_uid" != "$new" ] && uid_done=false
[ -n "$old_gid" ] && [ "$old_gid" != "$new" ] && gid_done=false
if $uid_done && $gid_done; then
  echo ok
  exit 0
fi

# The new number must be free (or already this account's).
other=$(getent passwd "$new" | cut -d: -f1 || true)
if ! $uid_done && [ -n "$other" ]; then
  echo "uid $new is taken by $other" >&2
  exit 1
fi
other=$(getent group "$new" | cut -d: -f1 || true)
if ! $gid_done && [ -n "$other" ]; then
  echo "gid $new is taken by $other" >&2
  exit 1
fi

# Stop what runs as the user; restart it once its files are re-owned.
# Masked meanwhile, so D-Bus activation can't start it again as the old uid.
units=""
if ! $uid_done; then
  units=$(ps -o unit= -u "$old_uid" | awk '$1 != "-"' | sort -u | tr '\n' ' ')
  if [ -n "$units" ]; then
    # shellcheck disable=SC2086
    systemctl mask --runtime --now $units
  fi
  usermod -u "$new" "$name"
fi
if ! $gid_done; then
  groupmod -g "$new" "$name"
fi

prune=(/nix /var/lib/machines)
while IFS= read -r src; do
  prune+=("$src")
done < <(sed -nE 's/^Bind(ReadOnly)?=([^:]+).*/\2/p' /etc/systemd/nspawn/*.nspawn 2>/dev/null)
args=()
for p in "${prune[@]}"; do
  args+=(-path "$p" -o)
done
unset 'args[${#args[@]}-1]'

# find exits non-zero when a file vanishes mid-walk; the check below is
# what decides success.
own() {
  find / /run /tmp /var/tmp /dev/shm -xdev \( "${args[@]}" \) -prune -o "$@" 2>/dev/null || true
}
if ! $uid_done; then
  own -uid "$old_uid" -exec chown -h "$new" {} +
fi
if ! $gid_done; then
  own -gid "$old_gid" -exec chgrp -h "$new" {} +
fi

# D-Bus policies and udev rules name accounts; both resolve the names to
# numbers only when they load. (polkit lost its bus name until dbus reloaded.)
systemctl reload dbus
udevadm control --reload

if [ -n "$units" ]; then
  # shellcheck disable=SC2086
  systemctl unmask --runtime $units
  # shellcheck disable=SC2086
  systemctl start $units
fi

left=""
$uid_done || left+=$(own -uid "$old_uid" -print)
$gid_done || left+=$(own -gid "$old_gid" -print)
if [ -n "$left" ]; then
  echo "still owned by the old number:" >&2
  echo "$left" >&2
  exit 1
fi
echo renumbered
