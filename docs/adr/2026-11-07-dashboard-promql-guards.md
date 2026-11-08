---
status: accepted
date: 2026-11-07
---

# Dashboard and rule PromQL must be checked statically and live

## Context and Problem Statement

Provisioned Grafana boards and Prometheus rules can reference scrape jobs,
job labels, or metric names that the fleet does not expose. Static CI only
checked that a `job=` literal existed as a scrape `job_name`, so
`disk_busy{job="truenas_scale"}` passed while the mapped series carry
`job="truenas"`. The live PromQL sample only checked four `up` series.
Dead panels and vacuous alerts shipped until a manual audit.

## Decision Drivers

* Zero-debt: a guard that never fails on empty or wrong data is not a guard
* Alert and dashboard `expr` fields must match live series
  ([alert-timeseries](../../.cursor/rules/alert-timeseries.mdc))
* CI stays lint-only for activation; live checks need the tailnet

## Considered Options

* Keep the four-series live sample and job-name-only static check
* Expand static checks in `check-dashboard-jobs.py` and replace the live
  sample with a variable-resolving metric audit
* Require Grafana rendering in CI

## Decision Outcome

Chosen option: "Expand static checks in `check-dashboard-jobs.py` and
replace the live sample with a variable-resolving metric audit", because
wrong `job` labels, remote-write leftovers, and missing mountstats flags
are decidable from the repo, and absence of current series is decidable
from Prometheus without a Grafana login.

### Consequences

* Good, because Graphite-mapped metrics cannot be queried under the wrong
  `job`, Graphite `match` regexes cannot use Go-RE2-illegal backreferences
  (graphite_exporter exits 1 on load), remote-write PromQL cannot linger
  without `remote_write`, and `node_mountstats_*` requires
  `--collector.mountstats` in the node_exporter ARGS that NFS clients use
* Good, because `make check-live-promql` audits metric **names** and
  literal `metric{label=...}` selectors against live series, so a wrong
  `kind=` cannot hide behind a present `__name__`
* Good, because (2026-11-08) it also fails when a loaded rule has
  `health != ok` or a `lastError`, when the loaded rule set differs from
  `rules.yaml` (a stale bind mount after a reload), and when any dashboard
  expr errors on evaluation. Grafana variables are substituted
  (`$__rate_interval`, `$interval` become `5m`; a label matcher on a
  variable becomes any non-empty value). An expr with a variable it cannot
  substitute is skipped and counted, and `scripts/test_check_live_promql.py`
  fails in merge CI if any real dashboard expr would be skipped. An empty
  dashboard result is not an error
* Bad, because the live job stays scheduled / manual and `allow_failure`
  (tailnet and TSDB flakiness); it does not block merge. It cannot tell a
  semantically wrong but well-formed expr from a right one

## Validation

* `make check-dashboard-jobs` (via `make check-obs-config` / `make ci`)
* `make check-live-promql` against `proxmox-observability-debian:9090`
* Unit tests in `scripts/test_check_dashboard_jobs.py`
* Unit tests in `scripts/test_check_live_promql.py` (`make test-check-live-promql`, in CI)

## Pros and Cons of the Options

### Keep the narrow checks

* Good, because cheap and quiet
* Bad, because it already missed TrueNAS job mismatch, NFS mountstats, and
  Mimir-era remote-write rules

### Expand static + live metric audit

* Good, because catches the failure modes that blanked boards
* Bad, because allowlists are needed for healthy-empty counters

### Require Grafana rendering in CI

* Good, because it matches what operators see
* Bad, because it needs Grafana auth, template variables, and a browser;
  too heavy for lint-only CI

## More Information

[prometheus.md](../services/prometheus.md),
[grafana.md](../services/grafana.md),
[deployments.md](../deployments.md),
[2026-11-06-observability-config-in-ansible](2026-11-06-observability-config-in-ansible.md).
