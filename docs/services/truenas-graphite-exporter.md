# TrueNAS Graphite Exporter Bridge Service Configuration

This document describes the deployment and configuration details of the **TrueNAS Graphite Exporter Bridge** service in
the `nixos-fleet` infrastructure.

## Overview

TrueNAS Scale natively exposes system performance statistics using the Graphite metric format (dot-separated syntax).
Because the central monitoring system is built on Prometheus (which uses label-value dimensions), a translation bridge
is required.

In this fleet, the bridge is deployed on **`proxmox-observability-debian`**.

## Networking and Ports

- **Graphite Receiver Port**: Listens on port **`9109`** (accepts Graphite data streams from TrueNAS over TCP/UDP).
- **Prometheus Scrape Port**: Exposes the translated metrics on port **`9108`** (TCP, HTTP).
- **Firewall**: Exposes receiver port `9109` to the Tailscale interface only.

## Metric Mappings

Mappings live in
[`roles/observability/files/graphite-mapping.yml`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/graphite-mapping.yml).
TrueNAS Netdata stamps `job="truenas"` and `instance="truenas-scale"` on
mapped series. Examples that still flow:

- **Memory**: `truenas.*.meminfo.*` → `physical_memory{kind=...}` (and legacy
  `truenas.*.system.ram.*` kept for older charts).
- **CPU**: `truenas.*.cpu_usage.*` / `truenas.*.system.cpu.*` →
  `cpu_total` / related.
- **Disk busy**: `truenas.*.disk_busy.*.busy` → `disk_busy`.
- **NIC operstate / clock**: `interface_operationstate`, `clock_synced`.

Some older Netdata charts (`zfspool`, `disk_util`, system iowait) no longer
appear in the Graphite stream. Do not leave vacuous alerts for them; capture
`:9109` before remapping. `disk_space` charts are OS mounts (`_root`,
`_var_log`), not `/mnt/ssd` or `/mnt/hdd`, so the Graphite feed carries no pool
state or capacity.

## Pool health (not Graphite)

Pool health comes from `proxmox`, not from this exporter
([ADR](../adr/2026-11-08-truenas-zpool-health-textfile.md)).
`truenas-zpool-metrics.timer` runs every 60 s and executes
`qm guest exec 100 -- zpool list -H -p` through the QEMU guest agent, then
writes `/var/lib/prometheus/node-exporter/truenas-zpool.prom`
(`job="node exporter"`, `host="proxmox"`):

- `truenas_zpool_state{pool,state}`: 1 for the current state, 0 for each other
  (`online`, `degraded`, `faulted`, `offline`, `unavail`, `removed`,
  `suspended`, `missing`, `unknown`). Expected pools are `boot-pool`, `hdd`,
  `ssd`; one that `zpool list` does not show is `missing`.
- `truenas_zpool_{size,allocated,free}_bytes{pool}`.
- `truenas_zpool_query_success` and `truenas_zpool_query_timestamp_seconds`.

A failed or malformed query writes only `query_success 0` and the timestamp, so
an unreachable NAS is never "all online". Check by hand with
`ssh root@proxmox systemctl start truenas-zpool-metrics.service` and read the
file. `hdd` is at 87% used (2026-11-08); there is no capacity alert yet, the
`fleet-truenas` panel shows the trend.

## Prometheus Scraper Integration

- **Scrape job**: `truenas_scale` → `proxmox-observability-debian:9108`
  (`up`, `graphite_last_processed_timestamp_seconds`).
- **Mapped series**: query with `job="truenas"`. Dashboards and alerts must
  not use `job="truenas_scale"` for mapped metrics
  ([check-dashboard-jobs](../../scripts/check-dashboard-jobs.py)).

## Alerting

Rules live in the `truenas` group in
[`roles/observability/files/rules.yaml`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml).
Dashboard: `fleet-truenas`.

| Alert | Catches |
|---|---|
| `TrueNASMetricsStale` | Graphite push stopped (`graphite_last_processed_timestamp_seconds`) |
| `TrueNASExporterDown` | scrape of `:9108` failed |
| `TrueNASMappedSeriesMissing` | partial loss: expected mapped series absent while Graphite still flows |
| `TrueNASMemoryLow` | non-reclaimable use `(total - available - ARC size) / total` above 90% (`available` excludes ARC on purpose) |
| `TrueNASDiskSaturated` | `avg_over_time(disk_busy[15m])` above 900 ms busy / s |
| `TrueNASPrimaryNicDown` | `enp6s16` operstate is not up |
| `TrueNASClockUnsynced` | `clock_synced=0` |
| `TrueNASZpoolUnhealthy` | any pool not `online` (`degraded`, `faulted`, `unavail`, `missing`, ...) for 2m, critical |
| `TrueNASZpoolCheckFailing` | `zpool list` unreadable from VM 100 for 10m (`truenas_zpool_query_success == 0`) |
| `TrueNASZpoolMetricStale` | `truenas-zpool-metrics` wrote nothing for 10m, or the series is gone |
