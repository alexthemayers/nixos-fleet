#!/usr/bin/env bash
# Put /app/Tdarr_Node on the SSD NFS temp share so job dirs
# (./tdarr-workDir2-<job>) do not fill the guest root overlay.
#
# Kernel overlayfs cannot use NFS as upperdir. Symlinking the image tree
# aside breaks Tdarr's realpath-based config (ExePath under /temp →
# /temp/configs). So: copy the image tree onto NFS once per image id,
# then bind that directory over /app/Tdarr_Node. Runs as root from
# ExecStartPost; enters the container user+mount namespaces for the bind.
# The node run script waits on /proc/self/mountinfo, not a file marker.
set -euo pipefail

home=/var/lib/tdarr
runtime=/run/user/3007
host_temp=/mnt/nfs/jellyfin/cache/tdarr-temp
export HOME="$home" XDG_RUNTIME_DIR="$runtime"

cid=""
image_id=""
for _ in $(seq 1 90); do
  # --replace can leave inspect pointing at a dying PID for a moment.
  state="$(runuser -u tdarr -- podman inspect -f '{{.State.Status}} {{.State.Pid}} {{.Image}}' tdarr 2>/dev/null || true)"
  status="$(printf '%s\n' "${state}" | awk '{print $1}')"
  pid="$(printf '%s\n' "${state}" | awk '{print $2}')"
  image_id="$(printf '%s\n' "${state}" | awk '{print $3}')"
  if [[ "${status}" == "running" && -n "${pid}" && "${pid}" != "0" && -e "/proc/${pid}/ns/mnt" ]]; then
    cid="${pid}"
    break
  fi
  sleep 1
done
if [[ -z "${cid}" ]]; then
  echo "tdarr container pid not ready" >&2
  exit 1
fi

stamp="${host_temp}/node-home/.image-id"
need_seed=1
if [[ -f "${stamp}" && -x "${host_temp}/node-home/Tdarr_Node" ]]; then
  if [[ "$(cat "${stamp}")" == "${image_id}" ]]; then
    need_seed=0
  fi
fi

if [[ "${need_seed}" -eq 1 ]]; then
  # Seed into a sibling dir, then replace atomically so a killed copy
  # never leaves a half-written tree stamped as ready.
  rm -rf "${host_temp}/node-home.new"
  mkdir -p "${host_temp}/node-home.new"
  cp -a "/proc/${cid}/root/app/Tdarr_Node/." "${host_temp}/node-home.new/"
  printf '%s\n' "${image_id}" > "${host_temp}/node-home.new/.image-id"
  rm -rf "${host_temp}/node-home"
  mv "${host_temp}/node-home.new" "${host_temp}/node-home"
fi

nsenter -t "${cid}" -m -U -- /bin/sh -c '
set -e
mkdir -p /temp/node-home
umount /app/Tdarr_Node 2>/dev/null || true
rm -f /temp/.node-bind-ready
mount --bind /temp/node-home /app/Tdarr_Node
'
