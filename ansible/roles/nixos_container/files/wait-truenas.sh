#!/bin/bash
# Try TrueNAS's NFS port once a second for up to ten minutes.
set -euo pipefail
deadline=$((SECONDS + 600))
while ((SECONDS < deadline)); do
  if timeout 2 bash -c "echo >/dev/tcp/192.168.3.9/2049" 2>/dev/null; then
    exit 0
  fi
  sleep 1
done
echo "timed out waiting for TrueNAS NFS" >&2
exit 1
