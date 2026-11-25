#!/usr/bin/env python3
"""Requeue every FileJSONDB row stuck on Transcode error.

Used after the workdir-bind / ENOSPC / first-day setup failures left
hundreds of Movies files on Transcode error. Does not print secrets.
Does not change pause or workers. Default is a dry run; --apply writes
Queued through the Tdarr API. Size-gate rejects and broken remuxes will
fail again when they run — that is expected.
"""

from __future__ import annotations

import argparse
import json
import sys
import urllib.error
import urllib.request
from pathlib import Path

DECISION = "Transcode error"
TARGET = "Queued"


def _post(base: str, api_key: str, payload: dict) -> object:
    req = urllib.request.Request(
        f"{base}/api/v2/cruddb",
        data=json.dumps({"data": payload}).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "x-api-key": api_key,
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        body = resp.read()
        if not body.strip():
            return None
        return json.loads(body)


def error_paths(base: str, api_key: str) -> list[str]:
    rows = _post(base, api_key, {"collection": "FileJSONDB", "mode": "getAll"})
    if not isinstance(rows, list):
        raise SystemExit(f"unexpected FileJSONDB response: {rows!r}")
    paths = [
        row["_id"]
        for row in rows
        if isinstance(row, dict)
        and row.get("TranscodeDecisionMaker") == DECISION
        and isinstance(row.get("_id"), str)
    ]
    return sorted(paths)


def _apply(base: str, api_key: str, paths: list[str]) -> int:
    queued = 0
    for path in paths:
        doc = _post(
            base,
            api_key,
            {"collection": "FileJSONDB", "mode": "getById", "docID": path},
        )
        decision = doc.get("TranscodeDecisionMaker") if isinstance(doc, dict) else None
        if decision != DECISION:
            print(f"skip decision={decision} {path}")
            continue
        _post(
            base,
            api_key,
            {
                "collection": "FileJSONDB",
                "mode": "update",
                "docID": path,
                "obj": {"TranscodeDecisionMaker": TARGET, "holdUntil": 0},
            },
        )
        queued += 1
        print(f"queued {path}")
    print(f"requeue changed={queued}")
    return queued


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tdarr-base", default="http://127.0.0.1:8265")
    parser.add_argument(
        "--node-config",
        type=Path,
        default=Path("/mnt/nfs/media/arr-stack/tdarr/configs/Tdarr_Node_Config.json"),
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="Set matching Transcode error files back to Queued",
    )
    args = parser.parse_args(argv)
    cfg = json.loads(args.node_config.read_text(encoding="utf-8"))
    key = cfg.get("apiKey")
    if not key:
        raise SystemExit(f"no apiKey in {args.node_config}")
    paths = error_paths(args.tdarr_base, key)
    print(f"transcode errors={len(paths)}")
    for path in paths:
        print(path)
    if not args.apply:
        return 0
    _apply(args.tdarr_base, key, paths)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except urllib.error.HTTPError as err:
        sys.stderr.write(f"Tdarr HTTP {err.code}\n")
        raise
