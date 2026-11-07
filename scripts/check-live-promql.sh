#!/usr/bin/env bash
# Instant-query dashboard and rule PromQL against live Prometheus.
# 1) Metric names referenced by exprs must exist in __name__.
# 2) Literal metric{label="..."} selectors in rules.yaml (no $vars, no
#    negative matchers) must return ≥1 series, unless they only appear
#    inside absent() or match the healthy-empty allowlist.
# Non-merge-blocking: scheduled / manual CI only (needs the tailnet).
# See docs/adr/2026-11-07-dashboard-promql-guards.md and docs/deployments.md.
set -euo pipefail

PROM_URL="${PROM_URL:-http://proxmox-observability-debian:9090}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OBS="$ROOT/collections/ansible_collections/fleet/debian_guest/roles/observability/files"

# Counters / info series that stay absent when healthy.
ALLOW_ABSENT_REGEX='^(loki_ingester_wal_corruptions_total|loki_boltdb_shipper_compact_tables_operation_total|loki_compactor_apply_retention_operation_total|vector_component_discarded_events_total|vector_component_errors_total|tailscale_keys_.*|ALERTS|ALERTS_FOR_STATE)$'
# Selectors that mean "find the bad state" — empty when healthy.
ALLOW_EMPTY_SELECTOR_REGEX='^(loki_ring_members\{state="UNHEALTHY"\})$'

python3 - "$PROM_URL" "$OBS" "$ALLOW_ABSENT_REGEX" "$ALLOW_EMPTY_SELECTOR_REGEX" <<'PY'
import json, re, sys, urllib.parse, urllib.request
from pathlib import Path

prom_url = sys.argv[1]
obs = Path(sys.argv[2])
allow_re = re.compile(sys.argv[3])
allow_empty_sel = re.compile(sys.argv[4])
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

AGG_CLAUSE = re.compile(
    r"\b(by|without|on|ignoring|group_left|group_right)\s*\([^)]*\)"
)
SELECTOR = re.compile(r"(?<![A-Za-z0-9_:])([a-zA-Z_:][a-zA-Z0-9_:]*)\s*(\{|\[)")
PAREN_METRIC = re.compile(r"\(\s*([a-zA-Z_:][a-zA-Z0-9_:]*)\s*\)")
FULL_SELECTOR = re.compile(
    r"(?<![A-Za-z0-9_:])([a-zA-Z_:][a-zA-Z0-9_:]*)\s*\{([^{}]*)\}"
)
ABSENT_WRAP = re.compile(
    r"absent\s*\(\s*([a-zA-Z_:][a-zA-Z0-9_:]*)\s*\{([^{}]*)\}\s*\)"
)
NEG_MATCHER = re.compile(r"(!=|!~)")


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


def instant(query: str):
    url = prom_url + "/api/v1/query?" + urllib.parse.urlencode({"query": query})
    with urllib.request.urlopen(url, timeout=30) as r:
        return json.load(r)["data"]["result"]


# Name audit: dashboards + rules
all_exprs = []
for path in sorted(dash_root.rglob("*.json")):
    walk_exprs(json.loads(path.read_text()), all_exprs)
rule_exprs = []
if rules.is_file():
    walk_exprs(yaml.safe_load(rules.read_text()) or {}, rule_exprs)
all_exprs.extend(rule_exprs)

metrics = set()
for expr in all_exprs:
    cleaned = re.sub(r'"[^"]*"', '""', expr)
    cleaned = AGG_CLAUSE.sub("", cleaned)
    for m in SELECTOR.finditer(cleaned):
        consider(m.group(1), metrics)
    for m in PAREN_METRIC.finditer(cleaned):
        consider(m.group(1), metrics)

with urllib.request.urlopen(prom_url + "/api/v1/label/__name__/values", timeout=30) as r:
    live = set(json.load(r)["data"])

missing = sorted(m for m in metrics if m not in live and not allow_re.match(m) and ":" not in m)

print(f"audited {len(metrics)} metric names from {len(all_exprs)} exprs against {prom_url}")
print(f"live __name__ count: {len(live)}")
if missing:
    print(f"MISSING NAMES ({len(missing)}):")
    for m in missing:
        print(f"  {m}")

# Blackbox down → probe_* scrapes are empty; warn but do not fail the selector pass.
blackbox_down = False
try:
    up = instant('up{job="blackbox"}')
    blackbox_down = not up or float(up[0]["value"][1]) == 0.0
except Exception:
    blackbox_down = True
if blackbox_down:
    print("note: blackbox exporter appears down; skipping probe_* selector checks")

# Selector audit: rules only (catch wrong label matchers like kind="available")
required: dict[str, str] = {}
absent_sels: set[str] = set()
for expr in rule_exprs:
    for m in ABSENT_WRAP.finditer(expr):
        absent_sels.add(f"{m.group(1)}{{{m.group(2)}}}")
    if "$" in expr:
        continue
    for m in FULL_SELECTOR.finditer(expr):
        name, body = m.group(1), m.group(2)
        if name in FUNCS or allow_re.match(name):
            continue
        if "_" not in name and ":" not in name:
            continue
        if ":" in name:
            continue  # recording rules
        if NEG_MATCHER.search(body):
            continue  # != / !~ often empty when healthy
        if blackbox_down and name.startswith("probe_"):
            continue
        sel = f"{name}{{{body}}}"
        if allow_empty_sel.match(sel):
            continue
        required.setdefault(sel, expr[:80].replace("\n", " "))

for sel in list(required):
    only_absent = True
    for expr in rule_exprs:
        if sel not in expr:
            continue
        stripped = ABSENT_WRAP.sub("", expr)
        if sel in stripped:
            only_absent = False
            break
    if only_absent and sel in absent_sels:
        del required[sel]

empty_sels = []
for sel in sorted(required):
    try:
        result = instant(f"count({sel})")
    except Exception as e:
        empty_sels.append(f"{sel} (query error: {e})")
        continue
    val = float(result[0]["value"][1]) if result else 0.0
    if val < 1:
        empty_sels.append(sel)

if empty_sels:
    print(f"EMPTY RULE SELECTORS ({len(empty_sels)}):")
    for s in empty_sels:
        print(f"  {s}")

if missing or empty_sels:
    sys.exit(1)
print(f"✓ live PromQL audit ok ({len(required)} rule selectors checked)")
PY
