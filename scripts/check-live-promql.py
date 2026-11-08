#!/usr/bin/env python3
"""Audit dashboard and rule PromQL against live Prometheus.

Passes (any failure exits 1):
1. Every metric name in a dashboard or rule expr exists in __name__.
2. Literal metric{label="..."} selectors in rules.yaml return >= 1 series
   (unless only inside absent() or on the healthy-empty allowlist).
3. Every loaded rule has health ok and no lastError.
4. The loaded rule set equals rules.yaml (a stale bind mount after a reload
   fails here).
5. Every dashboard expr evaluates without a parse or execution error, with
   Grafana variables substituted. An empty result is fine; an expr that still
   holds a variable this script cannot substitute is skipped and counted.
"""
import json
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter
from pathlib import Path

INTERVAL_VAR = re.compile(r"\$\{?(?:__rate_interval|__interval|__range|interval)\b\}?")
_VAR = r"(?:\$\{?[A-Za-z_]\w*(?::\w+)?\}?|\[\[\w+\]\])"
POS_LABEL_VAR = re.compile(r'(=~|=)\s*"' + _VAR + '"')
NEG_LABEL_VAR = re.compile(r'(!=|!~)\s*"' + _VAR + '"')
ANY_VAR = re.compile(_VAR)


def dashboard_query(expr: str):
    """Return (runnable_query, fully_resolved) for a dashboard expr.

    Interval variables become 5m. A label matcher on a variable becomes "any
    non-empty value" (positive) or "no exclusion" (negative). Any other use of
    a variable (topk($n, ...), offset, a bare token) is unresolved.
    """
    q = INTERVAL_VAR.sub("5m", expr)
    # Negative matchers first: POS_LABEL_VAR would otherwise match the `=` of `!=`.
    q = NEG_LABEL_VAR.sub('!="__none__"', q)
    q = POS_LABEL_VAR.sub('=~".+"', q)
    return q, ANY_VAR.search(q) is None


def rule_problems(live_groups, declared_names):
    """Problems between /api/v1/rules groups and the names in rules.yaml."""
    problems = []
    live = Counter()
    for group in live_groups:
        for rule in group.get("rules", []):
            live[rule["name"]] += 1
            health = rule.get("health")
            if health != "ok" or rule.get("lastError"):
                problems.append(
                    f"rule {rule['name']} health={health!r} lastError={rule.get('lastError', '')!r}"
                )
    declared = Counter(declared_names)
    for name in sorted(declared - live):
        problems.append(f"declared in rules.yaml but not loaded: {name}")
    for name in sorted(live - declared):
        problems.append(f"loaded but not in rules.yaml (stale rule file?): {name}")
    return problems


def declared_rule_names(rules_doc):
    names = []
    for group in (rules_doc or {}).get("groups", []):
        for rule in group.get("rules", []):
            name = rule.get("alert") or rule.get("record")
            if name:
                names.append(name)
    return names


def query_error(prom_url: str, query: str):
    """None when the query evaluates, otherwise the error text."""
    url = prom_url + "/api/v1/query?" + urllib.parse.urlencode({"query": query})
    try:
        with urllib.request.urlopen(url, timeout=30) as r:
            payload = json.load(r)
    except urllib.error.HTTPError as e:
        with e:
            try:
                return json.load(e).get("error", f"HTTP {e.code}")
            except Exception:
                return f"HTTP {e.code}"
    return None if payload.get("status") == "success" else payload.get("error", "unknown")


def main() -> None:
    prom_url, obs_arg, allow_arg, empty_arg = sys.argv[1:5]
    obs = Path(obs_arg)
    allow_re = re.compile(allow_arg)
    allow_empty_sel = re.compile(empty_arg)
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

    # Loaded rules: health, and parity with rules.yaml.
    with urllib.request.urlopen(prom_url + "/api/v1/rules", timeout=30) as r:
        live_groups = json.load(r)["data"]["groups"]
    rule_issues = rule_problems(live_groups, declared_rule_names(yaml.safe_load(rules.read_text())))
    if rule_issues:
        print(f"LOADED RULE PROBLEMS ({len(rule_issues)}):")
        for p in rule_issues:
            print(f"  {p}")

    # Dashboards: evaluate every expr with variables substituted.
    dash_errors = []
    evaluated = skipped = 0
    for path in sorted(dash_root.rglob("*.json")):
        exprs = []
        walk_exprs(json.loads(path.read_text()), exprs)
        for expr in dict.fromkeys(exprs):
            query, resolved = dashboard_query(expr)
            if not resolved:
                skipped += 1
                continue
            if blackbox_down and "probe_" in query:
                skipped += 1
                continue
            evaluated += 1
            err = query_error(prom_url, query)
            if err:
                dash_errors.append(f"{path.relative_to(dash_root)}: {err}: {' '.join(expr.split())[:100]}")
    print(f"dashboard exprs evaluated: {evaluated}, skipped (unresolved variable or blackbox down): {skipped}")
    if dash_errors:
        print(f"DASHBOARD EXPR ERRORS ({len(dash_errors)}):")
        for e in dash_errors:
            print(f"  {e}")

    if missing or empty_sels or rule_issues or dash_errors:
        sys.exit(1)
    print(
        f"✓ live PromQL audit ok ({len(required)} rule selectors, "
        f"{sum(len(g.get('rules', [])) for g in live_groups)} loaded rules, "
        f"{evaluated} dashboard exprs)"
    )

if __name__ == "__main__":
    main()
