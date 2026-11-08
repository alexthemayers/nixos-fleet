---
status: accepted
date: 2026-11-08
---

# TrueNAS pool health is read with `zpool list` over the guest agent

## Context and Problem Statement

TrueNAS (VM 100) has no SSH. Netdata stopped pushing `zfspool` charts over
Graphite (capture of `:9109`, 2026-11-07), so the `TrueNASZfsPool*` alerts were
removed in !40 as vacuous and nothing has watched `hdd`, `ssd` or `boot-pool`
since. A degraded mirror would be silent until a second disk failed. Where does
pool health come from?

## Decision Drivers

* The source must say `DEGRADED`/`FAULTED`/`UNAVAIL` itself, not infer it.
* An unreachable NAS must not read as healthy, and a stale reading must not
  linger.
* No new credential, port or service on TrueNAS, which is an appliance.

## Considered Options

* Remap a new Netdata chart through Graphite
* Run a ZFS exporter inside TrueNAS
* `zpool list` through the QEMU guest agent from the hypervisor, as a textfile

## Decision Outcome

Chosen option: "`zpool list` through the QEMU guest agent from the hypervisor,
as a textfile", because the hypervisor already runs a textfile collector and
`qm guest exec 100` already works, so TrueNAS gains nothing to patch or secure.

* `ansible/roles/monitoring/files/truenas-zpool-metrics.py`, run every 60 s by
  `truenas-zpool-metrics.timer` on `proxmox`, writes
  `/var/lib/prometheus/node-exporter/truenas-zpool.prom`:
  `truenas_zpool_state{pool,state}` (one series per known state, a stable label
  set), `truenas_zpool_{size,allocated,free}_bytes`,
  `truenas_zpool_query_success` and `truenas_zpool_query_timestamp_seconds`.
* The collector fails closed. A failed or malformed query publishes only
  `query_success 0` and the timestamp, never pool series. An expected pool
  (`boot-pool`, `hdd`, `ssd`) that `zpool list` does not show gets
  `state="missing"`.
* `TrueNASZpoolUnhealthy` (critical, any state but `online`, for 2m),
  `TrueNASZpoolCheckFailing` (warning, unreadable for 10m),
  `TrueNASZpoolMetricStale` (warning, no run for 10m).
* Dashboard `fleet-truenas`. Facts:
  [truenas-graphite-exporter.md](../services/truenas-graphite-exporter.md).

### Consequences

* Good, because the alert reads ZFS's own verdict
* Good, because "cannot read" is its own alert instead of a quiet healthy
* Bad, because the check depends on the guest agent in VM 100 and on `proxmox`;
  a hypervisor outage also blinds it (the `node exporter` target alerts cover
  that)
* Neutral, because it reads pool state only; scrub results and per-disk SMART
  stay in `fleet-smartctl` and the TrueNAS UI

## Validation

* `make test-truenas-zpool-metrics`: 28 tests over a stubbed `qm` (VM down,
  guest error, unfinished command, garbage, partial list, missing pool, failure
  replacing an earlier healthy file); nine mutations of the script each fail it.
* `promtool test rules` (`scripts/rule-tests/truenas-zpool.test.yaml`, in
  `make check-obs-config`): degraded and missing pools fire with the right
  labels; a healthy pool and a one-scrape blip do not; five rule mutations
  each fail it.
* Live on 2026-11-08: 27 state series, all three pools `online`, every
  expression evaluated against them, nothing firing.

## Pros and Cons of the Options

### Remap a new Netdata chart through Graphite

* Bad, because the chart disappeared once without notice; it is the thing that
  broke

### Run a ZFS exporter inside TrueNAS

* Good, because it exposes more detail
* Bad, because it is software on an appliance that updates itself

### `zpool list` over the guest agent (chosen)

* Good, because nothing is installed on TrueNAS
* Bad, because it only works while the VM and its agent are up
