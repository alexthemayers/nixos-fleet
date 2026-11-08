---
status: accepted
date: 2026-11-08
---

# A unit throttled at MemoryHigh is alerted from memory.events

## Context and Problem Statement

A unit that goes over `MemoryHigh` is throttled, not killed. systemd keeps it
`active`, `up` stays 1 while the kernel parks it in
`mem_cgroup_handle_over_high`, and it serves nothing. On 2026-11-08 blackbox
(`MemoryHigh` 64M) sat that way with 3M `memory.high` events, its `/metrics`
timed out and all 21 probes failed; Vaultwarden (128M) stalled the same way
during a pull. Nothing exported `memory.events`: the `cgroup_*` series in
Prometheus come from TrueNAS only. The existing alerts saw the downstream
failure (`EndpointDown`, `TargetDown`) after the fact, not the cause. How is a
throttled unit detected while it is still throttled?

## Decision Drivers

* Page cache fills most units to `MemoryHigh` on purpose (half the capped
  units run at 90-100%), so memory against the cap is not a signal.
* The alert must stay quiet on healthy units and on a startup burst, and fire
  on a real stall within about 20 minutes.
* [alerts-on-fix](../../.cursor/rules/alerts-on-fix.mdc) wants a series that
  would have fired before the next occurrence.

## Considered Options

* Alert on `current / high`
* Alert on the downstream probes only
* Export each unit's `memory.high` event count and alert on its rate

## Decision Outcome

Chosen option: "Export each unit's `memory.high` event count and alert on its
rate", because the event count is the symptom itself and separates healthy
units (about 0.01/s) from the incidents (about 100/s and 2,600/s) by more than
three orders of magnitude.

* `roles/monitoring/files/unit-memory-throttle.sh` writes
  `fleet_unit_memory_high_events_total`, `_high_bytes` and `_current_bytes`
  per capped service to the node-exporter textfile directory every 30 s, on
  every Debian guest.
* `UnitMemoryThrottled`: `rate(...[10m]) > 20` for 10 m, warning.
  `UnitMemoryMetricStale`: the file older than 600 s, so a dead timer is not
  silent.
* `HostMemoryStalled` (added 2026-11-08): `avg_over_time(rate(node_pressure_memory_waiting_seconds_total[5m])[30m:5m]) > 0.5`
  for 15 m, warning. A unit-agnostic backstop on kernel memory pressure, so a
  throttle the per-unit counter does not name still pages. Backtested over the
  7 days to 2026-11-08: it would have fired on
  `proxmox-observability-debian` from 2026-11-05 03:35, the first of the daily
  10-19 hour blackbox stalls that no alert caught, and once for 50 minutes on
  `proxmox-applications-debian` (2026-11-06); no other host in 7 days.
  I/O pressure is not alerted: five hosts sit above 0.25 for 4-38% of the time
  as normal operation (backups, NFS, builds).
* Dashboard `fleet-unit-memory`. Facts: [prometheus.md](../services/prometheus.md),
  [monitoring.md](../monitoring.md).

### Consequences

* Good, because the cause is alerted, not only its downstream effects
* Good, because the `for` and the 10 m window ignore startup bursts
* Bad, because the threshold is set from two incidents and one day of healthy
  data; a unit that legitimately churns (Chromium in `flaresolverr`, 137k
  lifetime events) may need an exclusion once it is seen to page
* Neutral, because a 30 s timer adds a small constant cost per guest

## Validation

* `make test-unit-memory-throttle`: six mutations of the script and role
  (wrong counter, no uncapped filter, scanning every cgroup, a non-atomic write,
  a private file mode, igpu-only install) each fail it.
* `promtool test rules` (`scripts/rule-tests/unit-memory.test.yaml`, in
  `make check-obs-config`): the 100/s and 2,600/s series fire with the right
  labels and annotations after `for`; a healthy unit, an Immich-style startup
  burst and a counter reset do not; six mutations of the rule (threshold too
  high or too low, raw counter, no `for`, stale threshold, stale matching every
  textfile) each fail it.
* Live on 2026-11-08: 31 series on four guests, both expressions evaluate over
  them, nothing firing, top rate 0.016/s.

## Pros and Cons of the Options

### Alert on `current / high`

* Bad, because 90-100% is normal for page-cache-heavy units

### Alert on the downstream probes only

* Bad, because it says a site is down, not why, and a unit with no probe has
  no alert

### Export the event count (chosen)

* Good, because it is the symptom
* Bad, because it is one more textfile script to keep running
