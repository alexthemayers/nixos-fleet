#!/usr/bin/env bash
# Instant-query dashboard and rule PromQL against live Prometheus. The passes
# (names, literal selectors, loaded-rule health and parity with rules.yaml,
# dashboard exprs with variables substituted) live in check-live-promql.py.
# Non-merge-blocking: scheduled / manual CI only (needs the tailnet).
# See docs/adr/2026-11-07-dashboard-promql-guards.md and docs/deployments.md.
set -euo pipefail

PROM_URL="${PROM_URL:-http://proxmox-observability-debian:9090}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OBS="$ROOT/collections/ansible_collections/fleet/debian_guest/roles/observability/files"

# Counters / info series that stay absent when healthy.
ALLOW_ABSENT_REGEX='^(loki_ingester_wal_corruptions_total|loki_boltdb_shipper_compact_tables_operation_total|loki_compactor_apply_retention_operation_total|vector_component_discarded_events_total|vector_component_errors_total|tailscale_keys_.*|ALERTS|ALERTS_FOR_STATE)$'
# Selectors that mean "find the bad state" — empty when healthy. Each entry
# needs a reason:
# - loki_ring_members UNHEALTHY: no unhealthy ring member.
# - apt_upgrades_pending: node_exporter emits it only for origins with pending
#   packages, so a fully patched host has no series. HostAptCacheStale (on
#   apt_package_cache_timestamp_seconds) covers a stuck collector.
# - caddy 502 for immich / ntfy 5xx: a counter child exists only after the
#   first such response.
ALLOW_EMPTY_SELECTOR_REGEX='^(loki_ring_members\{state="UNHEALTHY"\}|apt_upgrades_pending\{host="proxmox"\}|apt_upgrades_pending\{origin=~".\*security.\*"\}|caddy_http_request_duration_seconds_count\{exported_host="immich.alexmayers.co.za",code="502"\}|ntfy_http_requests_total\{http_code=~"5.."\})$'

exec python3 "$ROOT/scripts/check-live-promql.py" "$PROM_URL" "$OBS" "$ALLOW_ABSENT_REGEX" "$ALLOW_EMPTY_SELECTOR_REGEX"
