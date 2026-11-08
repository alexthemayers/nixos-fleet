#!/bin/bash
# Write per-unit memory.high pressure for node_exporter's textfile collector.
#
# A unit that hits MemoryHigh is not killed: the kernel throttles it in
# mem_cgroup_handle_over_high, systemd still says "active", and it serves
# nothing. Blackbox at 64M and Vaultwarden at 128M both sat like that on
# 2026-11-08 (3M and 41k memory.high events). No exporter publishes
# memory.events, so UnitMemoryThrottled reads this file. docs/monitoring.md
#
# FLEET_CGROUP_DIR and FLEET_TEXTFILE_DIR are overridable for the test.
set -euo pipefail

cg_dir=${FLEET_CGROUP_DIR:-/sys/fs/cgroup/system.slice}
out_dir=${FLEET_TEXTFILE_DIR:-/var/lib/prometheus/node-exporter}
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
  for dir in "$cg_dir"/*.service; do
    [ -d "$dir" ] || continue
    [ -r "$dir/memory.high" ] && [ -r "$dir/memory.events" ] && [ -r "$dir/memory.current" ] || continue
    high=$(cat "$dir/memory.high")
    [ "$high" = max ] && continue
    name=$(basename "$dir")
    printf 'fleet_unit_memory_high_events_total{name="%s"} %s\n' "$name" "$(events "$dir" high)"
    printf 'fleet_unit_memory_high_bytes{name="%s"} %s\n' "$name" "$high"
    printf 'fleet_unit_memory_current_bytes{name="%s"} %s\n' "$name" "$(cat "$dir/memory.current")"
  done
} > "$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$out"
