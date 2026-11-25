# Prometheus Monitoring Service Configuration

This document describes the deployment and configuration details of the **Prometheus** service in the `nixos-fleet`
infrastructure.

## Overview

Prometheus is a local server with 62 days of TSDB. It runs on
**`proxmox-observability-debian`**. There is no remote-write; Mimir is decommissioned
([local metrics and logs](../adr/2026-11-04-local-metrics-and-logs.md),
[decommission Garage and Mimir](../adr/2026-11-06-decommission-garage.md)).

## Networking and Ports

- **Internal Port**: `9090` (TCP, HTTP)
- **Reachability**: the process stays on tailnet port `9090`. The UI is
  `https://prometheus.alexmayers.co.za` with per-vhost forward-auth
  limited to Keycloak group `grafana admin`
  ([2026-11-12-prometheus-public-ui](../adr/2026-11-12-prometheus-public-ui.md)).
  Alertmanager has no public vhost. Lifecycle and admin APIs stay off.
- **Firewall**: Exposes port `9090` to the Tailscale interface only.

## Config source

Scrape jobs, Alertmanager, Graphite mapping, and alert rules are committed
files under
[`roles/observability/files/`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/).
Apply with `make deploy-debian-observability`.

## Scrape Targets Configuration

Scrape tasks live in `prometheus.yml` with a default interval of `30s`:

- **`blackbox_http`**: Probes public endpoints through the Blackbox Exporter
  on `proxmox-observability-debian:9115`. Targets are listed in the
  committed scrape file (keep them aligned with `fleet.apps`
  `probe.public`). Identity is OIDC discovery, not `/admin*`
  (CIDR-gated). Relabel:
  ```nix
  relabel_configs = [
    { source_labels = [ "__address__" ]; target_label = "__param_target"; }
    { source_labels = [ "__param_target" ]; target_label = "instance"; }
    { target_label = "__address__"; replacement = "proxmox-observability:9115"; }
  ];
  ```
  Alerts: [blackbox-exporter.md](blackbox-exporter.md).
- **`blackbox_http_internal`**: same prober, `fleet.internalHttpProbeTargets`
  (*arr stack, FlareSolverr, Tdarr, and Rustfin on
  `proxmox-applications-debian`).
- **`blackbox`**: scrapes the exporter process on `proxmox-observability-debian:9115`.
- **`caddy`**: Scrapes HTTP proxy performance metrics from `xcloud-caddy:2019`.
- **`prometheus`**: Scrapes `proxmox-observability:9090`.
- **`alertmanager`**: Scrapes `proxmox-observability:9093`. Alerts:
  `AlertmanagerConfigReloadFailed`, `AlertmanagerNotificationsFailing`.
  Dashboard: `fleet-alertmanager`.
- **`postgres`**: Scrapes PostgreSQL exporter on `xcloud-postgres:9187`.
- **`postgres_pgbouncer`**: Scrapes PgBouncer exporter on `xcloud-postgres`.
- **`systemd exporter`**: Fleet systemd units (crash-loop series live here). Includes the Debian guests `proxmox-applications-debian` and `proxmox-gitlab-debian` (binary from `fleet.debian_guest.monitoring`, bound to the tailnet address).
- **`node exporter`**: CPU, memory, disk, network, systemd counts on `:9100`
  for every inventory host. `--collector.mountstats` is enabled on NFS
  clients (NixOS via `config/observability.nix`, Debian guests via
  `debian_guest_node_exporter_args`, Proxmox hypervisor via ansible
  `packages` ARGS) so `node_mountstats_*` is per export. Alerts: `nfs`
  group ([how-to-configure-nfs-mounts.md](../how-to-configure-nfs-mounts.md)).
  Dashboard: `fleet-nfs`. After enable, head series were ≈ 92k; on
  2026-11-08 they were 94.5k (7-day max 96.5k, average 68k), with RSS 431 MiB
  (7-day max 662 MiB) against `MemoryHigh` 2G and `MemoryMax` 2.5G
  ([memory.md](../memory.md)). Judge headroom by RSS against the cap, not by the
  series count. A linear extrapolation from the 7-day peak puts `MemoryHigh`
  near 300k series; compaction and queries are not linear, so treat that as an
  upper bound and recheck RSS after any large scrape change.
- **`tailscale exporter`** / **`tailscale-client-metrics`**: DERP vs direct
  ([tailscale.md](tailscale.md#alerting-derp-vs-direct)).
- **`smokeping-probers`**: ICMP latency from the smokeping exporter.
  Dashboard: `fleet-smokeping`.
- **`keycloak`**, **`grafana`**, **`gitlab`**, **`gitlab-sidekiq`**,
  **`gitlab-runner`**, **`vikunja`**, **`ntfy`**, **`oauth2-proxy`**,
  **`vector`**, **`redis`**: native `/metrics` or the matching exporter on
  the service host. `gitlab` is Rails `/-/metrics` on `:8080`;
  `gitlab-sidekiq` is Sidekiq SLIs on `proxmox-gitlab-debian:8082` (tailnet
  only). Redis is three exporters on `xcloud-postgres:9121`/`9122`/`9123`
  (`oauth2-proxy`, `vikunja`, `paperless`), labelled `redis_instance`.
  Hostname:port jobs get a `host` relabel from the address. Blackbox URL
  probes do not (instance is the URL). Eval fails if a hostname:port job
  omits that relabel.
- **`loki`**: Scrapes `proxmox-observability-debian:3100`. Cluster alerts:
  [loki.md](loki.md#alerting).
- **`smartctl`**: `proxmox:9633` (ansible `smartctl_exporter` on the
  hypervisor).
- **`truenas_scale`**: Graphite exporter bridge on
  `proxmox-observability-debian:9108`. Mapped series use `job="truenas"`.
  Defined via the graphite mapping in
  [`roles/observability/files/graphite-mapping.yml`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/graphite-mapping.yml).
  Alerts:
  [truenas-graphite-exporter.md](truenas-graphite-exporter.md#alerting).

## Cardinality drops

Some jobs carry `metric_relabel_configs` in `prometheus.yml` that drop
series by name at scrape time so they never reach the TSDB:

- **`caddy`**: `caddy_rate_limit_process_time_seconds_*`, a histogram of the
  rate limiter's own bookkeeping per zone and handler.
- **`node exporter`**: `node_systemd_unit_state`, which duplicates the
  standalone systemd exporter per unit per state. The collector stays on for
  `node_systemd_units` and `node_systemd_socket_*`, which dashboards query.
- **`systemd exporter`**: the `systemd_unit_*_time_seconds` per-unit
  timestamps.

They were added to stay under Mimir's per-tenant series cap. Mimir is gone
([decommission-garage](../adr/2026-11-06-decommission-garage.md)); the drops
stay because they shrink the 62-day TSDB. Prometheus anchors relabel regexes,
so a trailing `.*` is needed to catch histogram `_bucket`/`_sum`/`_count`
children.

Before adding a name, confirm no rule, alert, or dashboard `expr` reads it.
Grep the `expr` values specifically: a Grafana panel can carry an unused name
in its legacy `"metric"` field while querying something else, which is
exactly the case for `node_systemd_unit_state`.

## Key Configurations

- **Log Format**: `--log.format=json`.
- **Retention**: `--storage.tsdb.retention.time=62d`.
- **Rules**: Prometheus evaluates
  [`rules.yaml`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml)
  and sends to Alertmanager on this guest (`:9093`).

## Alerting

`prometheus_*` rules (config reload, TSDB) are in the `prometheus` group.
There is no remote-write; do not re-add `prometheus_remote_storage_*`
panels or alerts. SMART is `smartctl` (hypervisor `:9633`), including
`SmartctlNvmeWearHigh` / `Critical` on `smartctl_device_percentage_used`.
Backups and kernel OOM are `backups` / `kernel-stability`. Dashboards:
`fleet-prometheus`, `fleet-smartctl`, `fleet-backups-kernel`.

Updates are the `updates` group: `HostSecurityUpdatesPending` (3 d),
`HostRebootRequired` (36 h), `HostUpdatesStale` (45 d), `HypervisorUpdatesStale`
(100 d), and `HostAptCacheStale`, all from `apt_upgrades_pending`,
`node_reboot_required`, and `apt_package_cache_timestamp_seconds` (the
node-exporter-collectors apt timer; the series is absent when nothing is
pending). Dashboard: `fleet-updates`. Process:
[updates.md](../runbooks/updates.md).

Throttled units are in the `unit-crash-loops` group beside the restart
alerts. A unit over `MemoryHigh` is throttled, not killed, so systemd says
`active` and `up` can stay 1 while it serves nothing (blackbox at 64M and
Vaultwarden at 128M on 2026-11-08). `UnitMemoryThrottled`
(`rate(fleet_unit_memory_high_events_total[10m]) > 20` for 10 m, warning) reads
`memory.events` from a node-exporter textfile written every 30 s by
`unit-memory-throttle.sh` on every Debian guest. `UnitMemoryMetricStale`
(`unit-memory.prom` older than 600 s) says when that file stops updating.
The threshold sits between healthy units (about 0.01 events/s) and the two
incidents (about 100/s and 2,600/s). Raw memory against the cap is not
alertable: page cache fills every unit to `MemoryHigh` on purpose. Dashboard:
`fleet-unit-memory`. Both alerts are unit-tested with synthetic series in
`scripts/rule-tests/unit-memory.test.yaml`, run by `make check-obs-config`.

`HostMemoryStalled` (`avg_over_time(rate(node_pressure_memory_waiting_seconds_total[5m])[30m:5m]) > 0.5`
for 15 m, warning, same group) is the unit-agnostic backstop: it reads kernel
memory pressure from node_exporter's `pressure` collector, so a stall on any
cgroup pages even when no unit's `memory.high` counter is exported. It comes
from the 2026-11-08 blackbox incident, which stalled
`proxmox-observability-debian` for 10-19 hours a day from 2026-11-05 with no
alert. Healthy hosts sit at 0.00-0.02. When it fires, find the unit with
`UnitMemoryThrottled` and `fleet-unit-memory`, then rank per-unit stall with
`awk '/^some/' /sys/fs/cgroup/system.slice/*/memory.pressure` (a restarted
unit's counters reset, which hides the culprit). I/O pressure is deliberately
not alerted: five hosts sit above 0.25 for 4-38% of the time in normal
operation. Tested in `scripts/rule-tests/host-memory-stalled.test.yaml`
(sustained, bursty, moderate and healthy shapes).

Media automation (`media-automation` group): `AppsGuestRootDiskHigh`
(apps guest `/` under 35% free for 15 m) and `TdarrServiceNotActive`
(`tdarr.service` not active for 5 m). Tested in
`scripts/rule-tests/media-automation.test.yaml`. Dashboard:
`fleet-media-automation`.

Dashboard and rule PromQL are gated in CI by
`make check-dashboard-jobs` (static; via `check-obs-config`) and
`make check-live-promql` (scheduled/manual, `allow_failure`, needs
tailnet). ADR:
[2026-11-07-dashboard-promql-guards](../adr/2026-11-07-dashboard-promql-guards.md).
