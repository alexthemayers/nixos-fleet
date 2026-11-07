#!/usr/bin/env python3
"""Fail when dashboard/rules PromQL references unknown scrape jobs or hosts.

Walks committed dashboard JSON and rules.yaml. Extracts job= / job=~ and
host= / host=~ literals. Variables ($job, $host) are skipped. Each job
literal must appear as a scrape_configs.job_name. Each host literal (or
regex) must match at least one name in fleet.inventory.hosts — a regex
that matches nothing is a vacuous pass and fails.

Also fails closed on:

* Graphite-mapped metrics queried under a job other than the mapping's
  ``job`` label (for example ``disk_busy{job="truenas_scale"}`` when the
  mapping sets ``job: truenas``).
* ``prometheus_remote_storage_*`` unless ``prometheus.yml`` has
  ``remote_write``.
* ``node_mountstats_*`` unless every checked node_exporter ARGS list
  enables ``--collector.mountstats``.
* Graphite ``match`` regexes that use backreferences (Go RE2 rejects them
  and graphite_exporter exits 1 on load).
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.stderr.write("check-dashboard-jobs.py needs PyYAML (python3-yaml)\n")
    sys.exit(2)

ROOT = Path(__file__).resolve().parents[1]
OBS = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/observability/files"
)
PROM = OBS / "prometheus.yml"
DASH_ROOT = OBS / "dashboards"
RULES = OBS / "rules.yaml"
GRAPHITE = OBS / "graphite-mapping.yml"
DEBIAN_NODE_ARGS = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/monitoring/defaults/main.yml"
)
PROXMOX_NODE_ARGS = ROOT / "ansible/roles/packages/tasks/main.yml"
NIXOS_NODE_ARGS = ROOT / "config/observability.nix"

# Word-ish boundary so exported_host= and similar do not match host=.
JOB_RE = re.compile(r'(?<![A-Za-z0-9_])job\s*(=|=~)\s*"([^"]+)"')
HOST_RE = re.compile(r'(?<![A-Za-z0-9_])host\s*(=|=~)\s*"([^"]+)"')
METRIC_RE = re.compile(r"\b([a-zA-Z_:][a-zA-Z0-9_:]*)\s*\{")
REMOTE_STORAGE_RE = re.compile(r"\bprometheus_remote_storage_[a-zA-Z0-9_]+")
MOUNTSTATS_RE = re.compile(r"\bnode_mountstats_[a-zA-Z0-9_]+")
# graphite_exporter uses Go RE2; backrefs like \2 make it exit on start.
GRAPHITE_BACKREF_RE = re.compile(r"\\[0-9]")


def scrape_jobs(path: Path) -> set[str]:
    data = yaml.safe_load(path.read_text())
    return {j["job_name"] for j in (data.get("scrape_configs") or []) if j.get("job_name")}


def has_remote_write(path: Path) -> bool:
    data = yaml.safe_load(path.read_text()) or {}
    return bool(data.get("remote_write"))


def walk_exprs(node: object, out: list[str]) -> None:
    if isinstance(node, dict):
        expr = node.get("expr")
        if isinstance(expr, str):
            out.append(expr)
        for v in node.values():
            walk_exprs(v, out)
    elif isinstance(node, list):
        for item in node:
            walk_exprs(item, out)


def matcher_literals(expr: str, pattern: re.Pattern[str]) -> list[tuple[str, str]]:
    """Return (op, literal) pairs. =~ values may be split on |."""
    found: list[tuple[str, str]] = []
    for op, val in pattern.findall(expr):
        if "$" in val:
            continue
        parts = re.split(r"\|", val) if op == "=~" else [val]
        for part in parts:
            part = part.strip()
            if not part or part in (".*", ".+"):
                continue
            found.append((op, part))
    return found


def job_literals(expr: str) -> list[str]:
    return [lit for _, lit in matcher_literals(expr, JOB_RE)]


def host_matches_inventory(op: str, lit: str, hosts: set[str]) -> bool:
    if op == "=":
        return lit in hosts
    try:
        rx = re.compile(lit)
    except re.error:
        return False
    return any(rx.search(h) for h in hosts)


def load_hosts(path: Path) -> set[str]:
    data = json.loads(path.read_text())
    if not isinstance(data, list):
        raise ValueError(f"{path}: expected a JSON list of host names")
    return {str(h) for h in data}


def graphite_metric_jobs(path: Path) -> dict[str, set[str]]:
    """Map Prometheus metric name -> set of job labels from graphite mappings."""
    data = yaml.safe_load(path.read_text()) or {}
    out: dict[str, set[str]] = {}
    for entry in data.get("mappings") or []:
        name = entry.get("name")
        labels = entry.get("labels") or {}
        job = labels.get("job")
        if not isinstance(name, str) or not isinstance(job, str):
            continue
        if "${" in name:
            continue
        out.setdefault(name, set()).add(job)
    return out


def graphite_job_labels(path: Path) -> set[str]:
    """Job label values Graphite mappings stamp on series (not scrape job_names)."""
    jobs: set[str] = set()
    for expected in graphite_metric_jobs(path).values():
        jobs.update(expected)
    return jobs


def graphite_match_errors(path: Path) -> list[str]:
    """Return human-readable errors for invalid Graphite match regexes."""
    data = yaml.safe_load(path.read_text()) or {}
    errors: list[str] = []
    for i, entry in enumerate(data.get("mappings") or []):
        match = entry.get("match")
        if not isinstance(match, str):
            continue
        name = entry.get("name", f"mapping[{i}]")
        if GRAPHITE_BACKREF_RE.search(match):
            errors.append(
                f"{name}: match has a backreference (Go RE2 rejects it): {match}"
            )
            continue
        try:
            re.compile(match)
        except re.error as e:
            errors.append(f"{name}: invalid regex {match!r}: {e}")
    return errors


def metric_job_pairs(expr: str) -> list[tuple[str, str, str]]:
    """Return (metric, op, job_literal) for metric{...job=...} selectors."""
    pairs: list[tuple[str, str, str]] = []
    for m in re.finditer(r"([a-zA-Z_:][a-zA-Z0-9_:]*)\s*\{([^}]*)\}", expr):
        metric, body = m.group(1), m.group(2)
        if "$" in metric:
            continue
        for op, lit in re.findall(
            r'(?<![A-Za-z0-9_])job\s*(=|=~)\s*"([^"]+)"', body
        ):
            if "$" in lit:
                continue
            parts = re.split(r"\|", lit) if op == "=~" else [lit]
            for part in parts:
                part = part.strip()
                if part and part not in (".*", ".+"):
                    pairs.append((metric, op, part))
    return pairs


def mountstats_enabled_in_text(text: str) -> bool:
    # Debian/Proxmox ARGS use --collector.mountstats; NixOS enabledCollectors
    # lists the bare name "mountstats".
    return (
        "--collector.mountstats" in text
        or "collector.mountstats" in text
        or '"mountstats"' in text
        or "'mountstats'" in text
    )


def collect_exprs() -> list[tuple[str, str]]:
    """Return (source_label, expr) pairs from dashboards and rules."""
    out: list[tuple[str, str]] = []
    for path in sorted(DASH_ROOT.rglob("*.json")):
        data = json.loads(path.read_text())
        found: list[str] = []
        walk_exprs(data, found)
        rel = str(path.relative_to(DASH_ROOT))
        for expr in found:
            out.append((rel, expr))
    if RULES.is_file():
        rules = yaml.safe_load(RULES.read_text()) or {}
        found: list[str] = []
        walk_exprs(rules, found)
        for expr in found:
            out.append(("rules.yaml", expr))
    return out


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if len(argv) != 1:
        sys.stderr.write(f"usage: {sys.argv[0]} <hosts.json>\n")
        return 2

    if not PROM.is_file():
        sys.stderr.write(f"missing {PROM}\n")
        return 1
    if not DASH_ROOT.is_dir():
        sys.stderr.write(f"missing {DASH_ROOT}\n")
        return 1

    try:
        hosts = load_hosts(Path(argv[0]))
    except (OSError, ValueError, json.JSONDecodeError) as e:
        sys.stderr.write(f"hosts.json: {e}\n")
        return 1
    if not hosts:
        sys.stderr.write("hosts.json is empty; refusing vacuous host check\n")
        return 1

    jobs = scrape_jobs(PROM)
    mapped = graphite_metric_jobs(GRAPHITE) if GRAPHITE.is_file() else {}
    # Mapped Graphite series carry labels.job (e.g. truenas), not the scrape
    # job_name (truenas_scale). Both are valid job= literals.
    known_jobs = jobs | graphite_job_labels(GRAPHITE) if GRAPHITE.is_file() else jobs
    unknown_jobs: dict[str, set[str]] = {}
    unknown_hosts: dict[str, set[str]] = {}
    wrong_graphite_job: dict[str, set[str]] = {}
    remote_storage_hits: set[str] = set()
    mountstats_hits: set[str] = set()

    dash_files = list(DASH_ROOT.rglob("*.json"))
    files = len(dash_files)
    pairs = collect_exprs()
    exprs = len(pairs)

    for source, expr in pairs:
        for lit in job_literals(expr):
            if lit not in known_jobs:
                unknown_jobs.setdefault(lit, set()).add(source)
        for op, lit in matcher_literals(expr, HOST_RE):
            if not host_matches_inventory(op, lit, hosts):
                unknown_hosts.setdefault(f"{op}:{lit}", set()).add(source)
        for metric, _op, job_lit in metric_job_pairs(expr):
            expected = mapped.get(metric)
            if expected and job_lit not in expected:
                key = f"{metric} job={job_lit!r} (want {sorted(expected)})"
                wrong_graphite_job.setdefault(key, set()).add(source)
        if REMOTE_STORAGE_RE.search(expr):
            remote_storage_hits.add(source)
        if MOUNTSTATS_RE.search(expr):
            mountstats_hits.add(source)

    failed = False
    if unknown_jobs:
        failed = True
        sys.stderr.write(
            "PromQL references scrape jobs that are not in "
            f"{PROM.relative_to(ROOT)}:\n"
        )
        for lit in sorted(unknown_jobs):
            where = ", ".join(sorted(unknown_jobs[lit]))
            sys.stderr.write(f"  job={lit!r} in {where}\n")

    if unknown_hosts:
        failed = True
        sys.stderr.write(
            "PromQL host= / host=~ literals match no fleet.inventory.hosts "
            "entry:\n"
        )
        for key in sorted(unknown_hosts):
            where = ", ".join(sorted(unknown_hosts[key]))
            sys.stderr.write(f"  host{key} in {where}\n")

    if wrong_graphite_job:
        failed = True
        sys.stderr.write(
            "Graphite-mapped metrics queried under the wrong job label "
            f"(see {GRAPHITE.relative_to(ROOT)}):\n"
        )
        for key in sorted(wrong_graphite_job):
            where = ", ".join(sorted(wrong_graphite_job[key]))
            sys.stderr.write(f"  {key} in {where}\n")

    if remote_storage_hits and not has_remote_write(PROM):
        failed = True
        where = ", ".join(sorted(remote_storage_hits))
        sys.stderr.write(
            "prometheus_remote_storage_* appears in PromQL but "
            f"{PROM.relative_to(ROOT)} has no remote_write:\n  {where}\n"
        )

    if mountstats_hits:
        missing_args: list[str] = []
        for path in (DEBIAN_NODE_ARGS, PROXMOX_NODE_ARGS, NIXOS_NODE_ARGS):
            if path.is_file() and not mountstats_enabled_in_text(path.read_text()):
                missing_args.append(str(path.relative_to(ROOT)))
        if missing_args:
            failed = True
            where = ", ".join(sorted(mountstats_hits))
            sys.stderr.write(
                "node_mountstats_* appears in PromQL but --collector.mountstats "
                "is missing from:\n"
            )
            for path in missing_args:
                sys.stderr.write(f"  {path}\n")
            sys.stderr.write(f"  referenced from: {where}\n")

    if GRAPHITE.is_file():
        g_errs = graphite_match_errors(GRAPHITE)
        if g_errs:
            failed = True
            sys.stderr.write(
                "graphite-mapping.yml match regexes invalid for Go RE2 "
                f"({GRAPHITE.relative_to(ROOT)}):\n"
            )
            for err in g_errs:
                sys.stderr.write(f"  {err}\n")

    if failed:
        return 1

    print(
        f"✓ Dashboard/rules job and host names match scrapes/inventory "
        f"({files} dashboards, {exprs} exprs, {len(jobs)} scrape jobs, "
        f"{len(hosts)} hosts)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
