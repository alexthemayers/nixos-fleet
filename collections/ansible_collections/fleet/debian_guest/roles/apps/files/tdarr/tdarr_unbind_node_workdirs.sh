#!/usr/bin/env bash
# Release the NFS bind over /app/Tdarr_Node before podman stop. The node
# keeps cwd there, so a plain umount is EBUSY and systemd then waits the
# full TimeoutStopSec. Kill the node, lazy-unmount, then stop the
# container. Runs as root from ExecStop (+).
set -euo pipefail

home=/var/lib/tdarr
runtime=/run/user/3007
export HOME="$home" XDG_RUNTIME_DIR="$runtime"

cid="$(runuser -u tdarr -- podman inspect -f '{{.State.Pid}}' tdarr 2>/dev/null || true)"
if [[ -n "${cid}" && "${cid}" != "0" && -e "/proc/${cid}/ns/mnt" ]]; then
  nsenter -t "${cid}" -m -U -- /bin/sh -c '
    pkill -TERM -f /app/Tdarr_Node/Tdarr_Node 2>/dev/null || true
    sleep 1
    pkill -KILL -f /app/Tdarr_Node/Tdarr_Node 2>/dev/null || true
    umount /app/Tdarr_Node 2>/dev/null || umount -l /app/Tdarr_Node 2>/dev/null || true
  ' || true
fi

runuser -u tdarr -- podman stop -t 15 tdarr 2>/dev/null || true
