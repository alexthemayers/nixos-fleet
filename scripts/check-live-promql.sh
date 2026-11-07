#!/usr/bin/env bash
# Instant-query dashboard and rule PromQL metric names against live Prometheus.
# Reports metrics with zero current series. Non-merge-blocking: scheduled /
# manual CI only (needs the tailnet). See docs/adr/2026-11-07-dashboard-promql-guards.md
# and docs/deployments.md.
set -euo pipefail

PROM_URL="${PROM_URL:-http://proxmox-observability-debian:9090}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OBS="$ROOT/collections/ansible_collections/fleet/debian_guest/roles/observability/files"

# Counters / info series that stay absent when healthy (first event, or no
# objects of that kind — e.g. zero Tailscale auth keys).
ALLOW_ABSENT_REGEX='^(loki_ingester_wal_corruptions_total|loki_boltdb_shipper_compact_tables_operation_total|loki_compactor_apply_retention_operation_total|vector_component_discarded_events_total|vector_component_errors_total|tailscale_keys_.*|ALERTS|ALERTS_FOR_STATE)$'

python3 - "$PROM_URL" "$OBS" "$ALLOW_ABSENT_REGEX" <<'PY'
import json, re, sys, urllib.request
from pathlib import Path

prom_url, obs, allow_re = sys.argv[1], Path(sys.argv[2]), re.compile(sys.argv[3])
dash_root = obs / "dashboards"
rules = obs / "rules.yaml"

try:
    import yaml
except ImportError:
    sys.stderr.write("PyYAML required (use .#ci-tools or nix-shell -p python3Packages.pyyaml)\n")
    sys.exit(2)

FUNCS = {
    "abs", "absent", "absent_over_time", "avg", "avg_over_time", "bottomk",
    "ceil", "changes", "clamp", "clamp_max", "clamp_min", "count",
    "count_over_time", "count_values", "day_of_month", "day_of_week",
    "days_in_month", "delta", "deriv", "exp", "floor", "group", "histogram_quantile",
    "holt_winters", "hour", "idelta", "increase", "irate", "label_join",
    "label_replace", "last_over_time", "ln", "log2", "log10", "max",
    "max_over_time", "min", "min_over_time", "minute", "month", "predict_linear",
    "present_over_time", "quantile", "quantile_over_time", "rate", "resets",
    "round", "scalar", "sgn", "sort", "sort_desc", "sqrt", "stddev",
    "stddev_over_time", "stdvar", "stdvar_over_time", "sum", "sum_over_time",
    "time", "timestamp", "topk", "vector", "year", "and", "or", "unless",
    "on", "ignoring", "group_left", "group_right", "by", "without", "bool",
    "offset", "inf", "nan",
}

# Drop label lists so by(user_id) does not look like a metric.
AGG_CLAUSE = re.compile(
    r"\b(by|without|on|ignoring|group_left|group_right)\s*\([^)]*\)"
)
# Instant/range selectors: name{ or name[
SELECTOR = re.compile(r"(?<![A-Za-z0-9_:])([a-zA-Z_:][a-zA-Z0-9_:]*)\s*(\{|\[)")
# Bare metric after aggregation strip: count(metric) / absent(metric)
PAREN_METRIC = re.compile(r"\(\s*([a-zA-Z_:][a-zA-Z0-9_:]*)\s*\)")


def walk_exprs(node, out):
    if isinstance(node, dict):
        if isinstance(node.get("expr"), str):
            out.append(node["expr"])
        for v in node.values():
            walk_exprs(v, out)
    elif isinstance(node, list):
        for v in node:
            walk_exprs(v, out)


def consider(name, sink):
    if name in FUNCS or name.startswith("$") or name.startswith("__"):
        return
    if "_" not in name and ":" not in name:
        return
    sink.add(name)


exprs = []
for path in sorted(dash_root.rglob("*.json")):
    walk_exprs(json.loads(path.read_text()), exprs)
if rules.is_file():
    walk_exprs(yaml.safe_load(rules.read_text()) or {}, exprs)

metrics = set()
for expr in exprs:
    cleaned = re.sub(r'"[^"]*"', '""', expr)
    cleaned = AGG_CLAUSE.sub("", cleaned)
    for m in SELECTOR.finditer(cleaned):
        consider(m.group(1), metrics)
    for m in PAREN_METRIC.finditer(cleaned):
        consider(m.group(1), metrics)

with urllib.request.urlopen(prom_url + "/api/v1/label/__name__/values", timeout=30) as r:
    live = set(json.load(r)["data"])

missing = sorted(m for m in metrics if m not in live and not allow_re.match(m))
missing = [m for m in missing if ":" not in m]

print(f"audited {len(metrics)} metric names from {len(exprs)} exprs against {prom_url}")
print(f"live __name__ count: {len(live)}")
if missing:
    print(f"MISSING ({len(missing)}):")
    for m in missing:
        print(f"  {m}")
    sys.exit(1)
print("✓ live PromQL metric audit ok")
PY
