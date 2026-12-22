#!/bin/bash
# Write Intel Xe GPU metrics for node_exporter's textfile collector.
set -euo pipefail
out=/var/lib/prometheus/node-exporter/intel-gpu.prom
tmp="${out}.tmp.$$"
# A failed run must not leave its half-written file (103 did, 2026-12-05 and 09).
trap 'rm -f "$tmp"' EXIT
mkdir -p /var/lib/prometheus/node-exporter
# The iGPU is the host's only DRM card.
card=0

# Engine time per systemd unit (Jellyfin, tdarr, Immich). The xe driver gives
# each DRM client, in /proc/<pid>/fdinfo, its busy cycles per engine
# (drm-cycles-*) and the GPU clock (drm-total-cycles-*). Busy/clock over the
# interval, times the wall time, is busy seconds: added to a running total per
# unit in $state, so a transcode that ends does not reset the counter. A
# client's first interval is not counted. Container processes are visible
# here; their cgroup path ends in the container's unit.
state=/var/lib/intel-gpu-telemetry
unit_engine_time() {
  mkdir -p "$state"
  touch "$state/clients" "$state/totals" "$state/caps"
  local now
  now=$(date +%s.%N)
  # Processes exit while this runs (its own children too): find, grep and awk
  # then fail, and under set -e that would stop the whole file (2026-12-09).
  { find /proc/[0-9]*/fd -lname '/dev/dri/*' 2>/dev/null || true; } | while read -r link; do
    pid=${link#/proc/}
    pid=${pid%%/*}
    unit=$(grep -oE '[^/]+\.service' "/proc/$pid/cgroup" 2>/dev/null | tail -1 || true)
    awk -v unit="${unit:-none}" '
      $1 == "drm-client-id:" { id = $2 }
      $1 ~ /^drm-cycles-/ { e = substr($1, 12); sub(":", "", e); busy[e] = $2 }
      $1 ~ /^drm-total-cycles-/ { e = substr($1, 18); sub(":", "", e); clock[e] = $2 }
      $1 ~ /^drm-engine-capacity-/ { e = substr($1, 21); sub(":", "", e); print "K", e, $2 }
      $1 ~ /^drm-resident-(gtt|system):$/ { res += $2 * ($3 == "KiB" ? 1024 : $3 == "MiB" ? 1048576 : 1) }
      END {
        if (id == "") exit
        print "R", id, unit, res + 0
        for (e in busy) print "C", id, unit, e, busy[e], clock[e]
      }' "/proc/$pid/fdinfo/${link##*/}" 2>/dev/null || true
  done > "$state/current"
  awk -v now="$now" -v st="$state" '
    FILENAME == st "/clients" { prev[$1 SUBSEP $2] = $3 " " $4 " " $5; next }
    FILENAME == st "/totals" { tot[$1 SUBSEP $2] = $3; next }
    FILENAME == st "/caps" { cap[$1] = $2; next }
    $1 == "K" { cap[$2] = $3; next }
    $1 == "R" { if (!(($2) in seen_r)) { seen_r[$2] = 1; res[$3] += $4 }; next }
    $1 == "C" {
      key = $2 SUBSEP $4
      if (key in seen) next
      seen[key] = 1
      if (!(($3 SUBSEP $4) in tot)) tot[$3 SUBSEP $4] = 0
      if (key in prev) {
        split(prev[key], p, " ")
        db = $5 - p[1]; dc = $6 - p[2]; dw = now - p[3]
        if (db >= 0 && dc > 0 && dw > 0 && dw < 120) tot[$3 SUBSEP $4] += db / dc * dw
      }
      clients = clients $2 " " $4 " " $5 " " $6 " " now "\n"
    }
    END {
      printf "%s", clients > (st "/clients.new")
      for (k in cap) print k, cap[k] > (st "/caps.new")
      print "# HELP intel_gpu_busy_seconds_total Engine time per unit: rcs render, ccs compute (HDR tone-mapping), vcs video decode/encode, vecs video enhance, bcs copy"
      print "# TYPE intel_gpu_busy_seconds_total counter"
      for (k in tot) {
        split(k, u, SUBSEP)
        printf "%s %s %.3f\n", u[1], u[2], tot[k] > (st "/totals.new")
        printf "intel_gpu_busy_seconds_total{unit=\"%s\",engine=\"%s\"} %.3f\n", u[1], u[2], tot[k]
      }
      print "# HELP intel_gpu_engine_capacity Instances of the engine: busy seconds per second can reach this"
      print "# TYPE intel_gpu_engine_capacity gauge"
      for (k in tot) { split(k, u, SUBSEP); e[u[2]] = 1 }
      for (k in e) printf "intel_gpu_engine_capacity{engine=\"%s\"} %d\n", k, (k in cap ? cap[k] : 1)
      print "# HELP intel_gpu_resident_bytes GPU buffers a unit holds in system RAM, not charged to its cgroup"
      print "# TYPE intel_gpu_resident_bytes gauge"
      for (k in res) printf "intel_gpu_resident_bytes{unit=\"%s\"} %d\n", k, res[k]
    }' "$state/clients" "$state/totals" "$state/caps" "$state/current"
  touch "$state/clients.new" "$state/caps.new" "$state/totals.new"
  mv -f "$state/clients.new" "$state/clients"
  mv -f "$state/caps.new" "$state/caps"
  mv -f "$state/totals.new" "$state/totals"
}
gt_base=/sys/class/drm/card$card/device/tile0
{
  echo "# HELP intel_gpu_frequency_actual_mhz Actual operating frequency of Intel Xe GPU engine"
  echo "# TYPE intel_gpu_frequency_actual_mhz gauge"
  echo "# HELP intel_gpu_frequency_cur_mhz Current requested frequency of Intel Xe GPU engine"
  echo "# TYPE intel_gpu_frequency_cur_mhz gauge"
  echo "# HELP intel_gpu_frequency_max_mhz Maximum frequency of Intel Xe GPU engine"
  echo "# TYPE intel_gpu_frequency_max_mhz gauge"
  echo "# HELP intel_gpu_frequency_min_mhz Minimum frequency of Intel Xe GPU engine"
  echo "# TYPE intel_gpu_frequency_min_mhz gauge"
  echo "# HELP intel_gpu_active_status Whether Intel Xe GPU tile is active (1) or sleeping in RC6 (0)"
  echo "# TYPE intel_gpu_active_status gauge"
  echo "# HELP intel_gpu_idle_residency_ms_total Cumulative idle residency of Intel Xe GPU tile in milliseconds"
  echo "# TYPE intel_gpu_idle_residency_ms_total counter"
  for gt in gt0 gt1; do
    if [ -d "$gt_base/$gt" ]; then
      act=$(cat "$gt_base/$gt/freq0/act_freq" 2>/dev/null || echo 0)
      cur=$(cat "$gt_base/$gt/freq0/cur_freq" 2>/dev/null || echo 0)
      max=$(cat "$gt_base/$gt/freq0/max_freq" 2>/dev/null || echo 0)
      min=$(cat "$gt_base/$gt/freq0/min_freq" 2>/dev/null || echo 0)
      status=$(cat "$gt_base/$gt/gtidle/idle_status" 2>/dev/null || echo unknown)
      idle_ms=$(cat "$gt_base/$gt/gtidle/idle_residency_ms" 2>/dev/null || echo 0)
      active=1
      if [ "$status" = gt-c6 ] || [ "$status" = gt-rc6 ]; then
        active=0
      fi
      printf 'intel_gpu_frequency_actual_mhz{gt="%s"} %s\n' "$gt" "$act"
      printf 'intel_gpu_frequency_cur_mhz{gt="%s"} %s\n' "$gt" "$cur"
      printf 'intel_gpu_frequency_max_mhz{gt="%s"} %s\n' "$gt" "$max"
      printf 'intel_gpu_frequency_min_mhz{gt="%s"} %s\n' "$gt" "$min"
      printf 'intel_gpu_active_status{gt="%s",status="%s"} %s\n' "$gt" "$status" "$active"
      printf 'intel_gpu_idle_residency_ms_total{gt="%s"} %s\n' "$gt" "$idle_ms"
    fi
  done
  echo "# HELP intel_gpu_drm_clients_total Count of processes holding open DRM file descriptors to Intel GPU"
  echo "# TYPE intel_gpu_drm_clients_total gauge"
  clients_file=/sys/kernel/debug/dri/$card/clients
  clients=0
  if [ -r "$clients_file" ]; then
    total_lines=$(wc -l < "$clients_file" || echo 1)
    if [ "$total_lines" -gt 1 ]; then
      clients=$((total_lines - 1))
    fi
  fi
  echo "intel_gpu_drm_clients_total $clients"
  echo "# HELP intel_gpu_resets_total Count of GPU engine or whole-GT resets, or driver wedged events, this boot"
  echo "# TYPE intel_gpu_resets_total counter"
  # One hung job can reset the whole GT ("GT1: reset started") with no
  # "Engine reset" line (2026-12-22).
  resets=$(journalctl -k -b --no-pager -q 2>/dev/null | grep -ciE 'xe.*(gpu hang|engine reset|gt[0-9]+: reset started|wedged)' || true)
  echo "intel_gpu_resets_total ${resets:-0}"
  unit_engine_time
} > "$tmp"
mv -f "$tmp" "$out"
