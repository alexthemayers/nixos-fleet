#!/bin/bash
# Write per-unit memory.high pressure for node_exporter's textfile collector.
#
# A unit that hits MemoryHigh is not killed: the kernel throttles it in
# mem_cgroup_handle_over_high, systemd still says "active", and it serves
# nothing. Blackbox at 64M and Vaultwarden at 128M both sat like that on
# 2026-11-08 (3M and 41k memory.high events). No exporter publishes
# memory.events, so UnitMemoryThrottled reads this file.
#
# memory.current counts page cache, which fills to any cap; anon is the
# unit's own memory, what caps are sized from (docs/decisions.md).
#
# Runs in the proxmox container and on the cloud VMs
# (services/unit-memory-throttle.nix), and on the proxmox host (roles/
# monitoring). $1 is the textfile directory. The host shares that directory
# with the container, so it passes $2=host: its own file, and a machine label
# so the two never write the same series.
set -euo pipefail

cg_dir=/sys/fs/cgroup/system.slice
out_dir=${1:-/var/lib/prometheus-node-exporter}
machine=${2:-}
out="$out_dir/unit-memory${machine:+-$machine}.prom"
tmp="$out.tmp.$$"
trap 'rm -f "$tmp"' EXIT

mkdir -p "$out_dir"

# Only units with a cap: "max" in memory.high means no MemoryHigh is set.
events() { awk -v k="$2" '$1 == k { print $2 }' "$1/memory.events"; }

{
  echo "# HELP fleet_unit_memory_high_events_total Times the unit's cgroup went over MemoryHigh and was throttled"
  echo "# TYPE fleet_unit_memory_high_events_total counter"
  echo "# HELP fleet_unit_memory_high_bytes The unit's MemoryHigh"
  echo "# TYPE fleet_unit_memory_high_bytes gauge"
  echo "# HELP fleet_unit_memory_current_bytes The unit's cgroup memory.current"
  echo "# TYPE fleet_unit_memory_current_bytes gauge"
  echo "# HELP fleet_unit_memory_anon_bytes The unit's own memory (memory.stat anon), page cache excluded"
  echo "# TYPE fleet_unit_memory_anon_bytes gauge"
  echo "# HELP fleet_unit_memory_swap_bytes The unit's cgroup memory.swap.current"
  echo "# TYPE fleet_unit_memory_swap_bytes gauge"
  echo "# HELP fleet_unit_memory_swapin_pages_total Pages the unit read back from swap (memory.stat pswpin)"
  echo "# TYPE fleet_unit_memory_swapin_pages_total counter"
  # Units in their own slice (Immich: system-immich.slice) sit one level down.
  # User managers (user@2003: the rootless Invidious companion) hold their
  # users' containers.
  for dir in "$cg_dir"/*.service "$cg_dir"/*.slice/*.service /sys/fs/cgroup/user.slice/*/user@*.service; do
    [ -d "$dir" ] || continue
    high=$(cat "$dir/memory.high" 2>/dev/null) || continue
    [ "$high" = max ] && continue
    # A unit that exits mid-loop (a oneshot such as media-telemetry) takes its
    # cgroup with it. Skip it: one empty value and node_exporter rejects the
    # whole file (2026-12-16).
    events=$(events "$dir" high 2>/dev/null) || continue
    current=$(cat "$dir/memory.current" 2>/dev/null) || continue
    anon=$(awk '$1 == "anon" { print $2 }' "$dir/memory.stat" 2>/dev/null) || continue
    swapin=$(awk '$1 == "pswpin" { print $2 }' "$dir/memory.stat" 2>/dev/null) || continue
    swap=$(cat "$dir/memory.swap.current" 2>/dev/null || echo 0)
    [ -n "$events" ] && [ -n "$current" ] && [ -n "$anon" ] && [ -n "$swapin" ] || continue
    labels="name=\"$(basename "$dir")\"${machine:+,machine=\"$machine\"}"
    printf 'fleet_unit_memory_high_events_total{%s} %s\n' "$labels" "$events"
    printf 'fleet_unit_memory_high_bytes{%s} %s\n' "$labels" "$high"
    printf 'fleet_unit_memory_current_bytes{%s} %s\n' "$labels" "$current"
    printf 'fleet_unit_memory_anon_bytes{%s} %s\n' "$labels" "$anon"
    printf 'fleet_unit_memory_swap_bytes{%s} %s\n' "$labels" "$swap"
    printf 'fleet_unit_memory_swapin_pages_total{%s} %s\n' "$labels" "$swapin"
  done
  # A switch leaves the old kernel running until a reboot (HostRebootRequired).
  # Only a booted NixOS has this link: apt.prom covers the Debian host.
  if [ -e /run/booted-system/kernel ]; then
    reboot=0
    [ "$(readlink /run/booted-system/kernel)" = "$(readlink /run/current-system/kernel)" ] || reboot=1
    echo "# HELP node_reboot_required The running kernel is not the installed one"
    echo "# TYPE node_reboot_required gauge"
    echo "node_reboot_required $reboot"
  fi
} > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$out"
