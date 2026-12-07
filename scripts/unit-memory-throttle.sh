#!/bin/bash
# Write per-unit memory.high pressure for node_exporter's textfile collector.
#
# A unit that hits MemoryHigh is not killed: the kernel throttles it in
# mem_cgroup_handle_over_high, systemd still says "active", and it serves
# nothing. Blackbox at 64M and Vaultwarden at 128M both sat like that on
# 2026-11-08 (3M and 41k memory.high events). No exporter publishes
# memory.events, so UnitMemoryThrottled reads this file.
#
# Runs in the proxmox container (services/unit-memory-throttle.nix), which
# passes its textfile directory as $1.
set -euo pipefail

cg_dir=/sys/fs/cgroup/system.slice
out_dir=${1:-/var/lib/prometheus-node-exporter}
out="$out_dir/unit-memory.prom"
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
  echo "# HELP fleet_unit_memory_swap_bytes The unit's cgroup memory.swap.current"
  echo "# TYPE fleet_unit_memory_swap_bytes gauge"
  echo "# HELP fleet_unit_memory_swapin_pages_total Pages the unit read back from swap (memory.stat pswpin)"
  echo "# TYPE fleet_unit_memory_swapin_pages_total counter"
  # Units in their own slice (Immich: system-immich.slice) sit one level down.
  for dir in "$cg_dir"/*.service "$cg_dir"/*.slice/*.service; do
    [ -d "$dir" ] || continue
    [ -r "$dir/memory.high" ] && [ -r "$dir/memory.events" ] && [ -r "$dir/memory.current" ] || continue
    high=$(cat "$dir/memory.high")
    [ "$high" = max ] && continue
    name=$(basename "$dir")
    printf 'fleet_unit_memory_high_events_total{name="%s"} %s\n' "$name" "$(events "$dir" high)"
    printf 'fleet_unit_memory_high_bytes{name="%s"} %s\n' "$name" "$high"
    printf 'fleet_unit_memory_current_bytes{name="%s"} %s\n' "$name" "$(cat "$dir/memory.current")"
    printf 'fleet_unit_memory_swap_bytes{name="%s"} %s\n' "$name" "$(cat "$dir/memory.swap.current" 2>/dev/null || echo 0)"
    printf 'fleet_unit_memory_swapin_pages_total{name="%s"} %s\n' "$name" "$(awk '$1 == "pswpin" { print $2 }' "$dir/memory.stat")"
  done
} > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$out"
