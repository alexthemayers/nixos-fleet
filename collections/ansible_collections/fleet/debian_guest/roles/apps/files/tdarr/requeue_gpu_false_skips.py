#!/usr/bin/env python3
"""Requeue files whose latest transcode died on a missing av1_qsv encoder.

Those jobs took the hardware-check output when it had no flow edge, so
Tdarr marked them Not required. A newer report that reached ffmpeg is
left alone. Does not print secrets. Does not change pause or workers.
Default is a dry run; --apply writes Queued through the Tdarr API.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

ORIGINAL = re.compile(r'Received file, original: "([^"]+)"')
DISABLED = "Encoder av1_qsv is disabled"
DEAD_END = "No next plugin"
ENCODED = "fleet ffmpeg"


def report_is_false_skip(text: str) -> bool:
    return DISABLED in text and DEAD_END in text and ENCODED not in text


def newest_reports(reports: Path) -> dict[str, str]:
    newest: dict[str, tuple[float, str]] = {}
    for path in reports.rglob("*"):
        if not path.is_file() or "transcode" not in path.name:
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        match = ORIGINAL.search(text)
        if not match:
            continue
        original = match.group(1)
        mtime = path.stat().st_mtime
        prev = newest.get(original)
        if prev is None or mtime >= prev[0]:
            newest[original] = (mtime, text)
    return {path: text for path, (_, text) in newest.items()}


def false_skip_paths(reports: Path) -> list[str]:
    found = newest_reports(reports)
    return sorted(path for path, text in found.items() if report_is_false_skip(text))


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
    with urllib.request.urlopen(req, timeout=60) as resp:
        body = resp.read()
        if not body.strip():
            return None
        return json.loads(body)


def _apply(base: str, api_key: str, paths: list[str]) -> int:
    queued = 0
    for path in paths:
        doc = _post(
            base,
            api_key,
            {"collection": "FileJSONDB", "mode": "getById", "docID": path},
        )
        decision = doc.get("TranscodeDecisionMaker") if isinstance(doc, dict) else None
        if decision != "Not required":
            print(f"skip decision={decision} {path}")
            continue
        _post(
            base,
            api_key,
            {
                "collection": "FileJSONDB",
                "mode": "update",
                "docID": path,
                "obj": {"TranscodeDecisionMaker": "Queued", "holdUntil": 0},
            },
        )
        queued += 1
        print(f"queued {path}")
    print(f"requeue changed={queued}")
    return queued


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--reports",
        type=Path,
        default=Path("/mnt/nfs/media/arr-stack/tdarr/server/Tdarr/DB2/JobReports"),
    )
    parser.add_argument("--tdarr-base", default="http://127.0.0.1:8265")
    parser.add_argument(
        "--node-config",
        type=Path,
        default=Path("/mnt/nfs/media/arr-stack/tdarr/configs/Tdarr_Node_Config.json"),
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="Set matching Not required files back to Queued",
    )
    args = parser.parse_args(argv)
    paths = false_skip_paths(args.reports)
    print(f"false skips={len(paths)}")
    for path in paths:
        print(path)
    if not args.apply:
        return 0
    cfg = json.loads(args.node_config.read_text(encoding="utf-8"))
    key = cfg.get("apiKey")
    if not key:
        raise SystemExit(f"no apiKey in {args.node_config}")
    _apply(args.tdarr_base, key, paths)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except urllib.error.HTTPError as err:
        sys.stderr.write(f"Tdarr HTTP {err.code}\n")
        raise
