#!/usr/bin/env python3
# Managed by Ansible — see ansible/roles/monitoring/
"""Publish TrueNAS ZFS pool health to the node-exporter textfile directory.

TrueNAS (VM 100) has no SSH and Netdata no longer pushes pool state over
Graphite, so the hypervisor asks the guest agent to run `zpool list` and writes
the result for node_exporter. One run writes one file, atomically.

What it publishes
  truenas_zpool_state{pool,state}     1 for the pool's state, 0 for every other
                                      known state (stable label set). An
                                      expected pool that `zpool list` does not
                                      show gets state="missing".
  truenas_zpool_{size,allocated,free}_bytes{pool}
  truenas_zpool_query_success         1 when the query returned usable output
  truenas_zpool_query_timestamp_seconds   every run, success or not

A failed query publishes ONLY query_success 0 and the timestamp. It never
publishes pool series, so an unreachable NAS cannot read as "all online" and a
stale pool state cannot linger. TrueNASZpoolCheckFailing covers that case.

Exit status is 0 whenever the file was written (a failed query is data, not a
unit failure) and 1 when it could not be.
"""

import json
import os
import subprocess
import sys
import tempfile
import time

OUTPUT_DIR = os.environ.get("FLEET_TEXTFILE_DIR", "/var/lib/prometheus/node-exporter")
OUTPUT_NAME = "truenas-zpool.prom"
VMID = os.environ.get("TRUENAS_VMID", "100")
QM = os.environ.get("QM", "qm")
EXPECTED_POOLS = os.environ.get("TRUENAS_EXPECTED_POOLS", "boot-pool hdd ssd").split()
QUERY_TIMEOUT = int(os.environ.get("TRUENAS_QUERY_TIMEOUT", "25"))

# `zpool list` HEALTH values, lower-cased, plus the two this script adds.
STATES = (
    "online",
    "degraded",
    "faulted",
    "offline",
    "unavail",
    "removed",
    "suspended",
    "missing",
    "unknown",
)
ZPOOL_ARGS = ["/usr/sbin/zpool", "list", "-H", "-p", "-o", "name,health,size,allocated,free"]


class QueryError(Exception):
    """The guest did not return usable `zpool list` output."""


def query_zpool_list() -> str:
    """The raw `zpool list` output from the guest, or raise QueryError."""
    cmd = [QM, "guest", "exec", VMID, "--timeout", str(QUERY_TIMEOUT), "--", *ZPOOL_ARGS]
    try:
        proc = subprocess.run(
            cmd, capture_output=True, text=True, timeout=QUERY_TIMEOUT + 15, check=False
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise QueryError(f"qm guest exec did not run: {exc}") from exc
    if proc.returncode != 0:
        raise QueryError(f"qm guest exec exited {proc.returncode}: {proc.stderr.strip()[:200]}")
    try:
        reply = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise QueryError(f"qm guest exec printed no JSON: {exc}") from exc
    if not isinstance(reply, dict) or reply.get("exited") != 1:
        raise QueryError("the command in the guest did not finish")
    if reply.get("exitcode") != 0:
        raise QueryError(f"zpool list exited {reply.get('exitcode')} in the guest")
    out = reply.get("out-data")
    if not isinstance(out, str):
        raise QueryError("the guest returned no output")
    return out


def parse_pools(out: str) -> dict[str, dict]:
    """name -> {state, size, allocated, free} from `zpool list -H -p` output.

    An empty output means no pools, which is valid (every expected pool then
    reads as missing). A malformed line raises QueryError rather than being
    skipped: a half-parsed list must not look healthy.
    """
    pools: dict[str, dict] = {}
    for line in out.splitlines():
        if not line.strip():
            continue
        fields = line.split("\t")
        if len(fields) != 5:
            raise QueryError(f"unparseable zpool list line: {line[:80]!r}")
        name, health, size, allocated, free = fields
        try:
            sizes = (int(size), int(allocated), int(free))
        except ValueError as exc:
            raise QueryError(f"non-numeric size in line: {line[:80]!r}") from exc
        state = health.strip().lower()
        pools[name] = {
            "state": state if state in STATES else "unknown",
            "size": sizes[0],
            "allocated": sizes[1],
            "free": sizes[2],
        }
    return pools


def render(pools: dict[str, dict] | None, now: float) -> str:
    """Prometheus text for one run. `pools` is None when the query failed."""
    lines = [
        "# HELP truenas_zpool_query_success 1 when zpool list returned usable output from the TrueNAS VM",
        "# TYPE truenas_zpool_query_success gauge",
        f"truenas_zpool_query_success {0 if pools is None else 1}",
        "# HELP truenas_zpool_query_timestamp_seconds Unix time of the last run, success or not",
        "# TYPE truenas_zpool_query_timestamp_seconds gauge",
        f"truenas_zpool_query_timestamp_seconds {int(now)}",
    ]
    if pools is None:
        return "\n".join(lines) + "\n"

    seen = dict(pools)
    for name in EXPECTED_POOLS:
        seen.setdefault(name, {"state": "missing"})

    lines += [
        "# HELP truenas_zpool_state 1 for the pool's current state, 0 for every other state",
        "# TYPE truenas_zpool_state gauge",
    ]
    for name in sorted(seen):
        for state in STATES:
            lines.append(
                f'truenas_zpool_state{{pool="{name}",state="{state}"}} '
                f'{1 if seen[name]["state"] == state else 0}'
            )
    for metric, key in (
        ("size", "size"),
        ("allocated", "allocated"),
        ("free", "free"),
    ):
        lines += [
            f"# HELP truenas_zpool_{metric}_bytes Pool {metric} bytes from zpool list",
            f"# TYPE truenas_zpool_{metric}_bytes gauge",
        ]
        for name in sorted(pools):
            lines.append(f'truenas_zpool_{metric}_bytes{{pool="{name}"}} {pools[name][key]}')
    return "\n".join(lines) + "\n"


def write_atomic(text: str) -> None:
    os.makedirs(OUTPUT_DIR, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=OUTPUT_DIR, prefix=f".{OUTPUT_NAME}.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.chmod(tmp, 0o644)
        os.replace(tmp, os.path.join(OUTPUT_DIR, OUTPUT_NAME))
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def main() -> int:
    try:
        pools = parse_pools(query_zpool_list())
    except QueryError as exc:
        sys.stderr.write(f"truenas-zpool-metrics: {exc}\n")
        pools = None
    try:
        write_atomic(render(pools, time.time()))
    except OSError as exc:
        sys.stderr.write(f"truenas-zpool-metrics: cannot write {OUTPUT_DIR}: {exc}\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
