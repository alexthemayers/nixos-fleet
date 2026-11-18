#!/usr/bin/env python3
"""Install the Fleet AV1 Tdarr flow and point Movies at it.

Reads the live Tdarr API key and Radarr/Sonarr ApiKey values from the
guest. Does not print secrets. Does not change pauseAllNodes or worker
counts. Idempotent: upserts flow id fleet-av1, rewrites the Movies
library decisionMaker to Flows, and sets library cache to /temp.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

FLOW_ID = "fleet-av1"
MOVIES_NAME = "Movies"
# Library cache must be the NFS /temp volume (jellyfin/cache/tdarr-temp).
# A value of "." makes Tdarr treat the server/node tree as cache and scan
# image files as leftovers (2026-11-15).
MOVIES_CACHE = "/temp"
CLASSIC_PLUGIN = "Tdarr_Plugin_fleet_hevc"
FORBIDDEN_PLUGINS = {
    "ffmpegCommandStart",
    "ffmpegCommandExecute",
    "ffmpegCommandSetContainer",
}


def _read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def _api_key_from_xml(path: Path) -> str:
    root = ET.parse(path).getroot()
    key = root.findtext("ApiKey")
    if not key:
        raise SystemExit(f"no ApiKey in {path}")
    return key


def _tdarr_key(node_config: Path) -> str:
    cfg = json.loads(_read_text(node_config))
    key = cfg.get("apiKey")
    if not key:
        raise SystemExit(f"no apiKey in {node_config}")
    return key


def _wrap_classify(source: str) -> str:
    # Drop the CommonJS export and drive classifyAndPlan from the flow.
    body = source
    marker = "module.exports"
    idx = body.rfind(marker)
    if idx == -1:
        raise SystemExit("fleet_classify.js missing module.exports")
    body = body[:idx].rstrip()
    return f"""{body}

module.exports = async (args) => {{
  const probe = (args.inputFileObj && args.inputFileObj.ffProbeData) || {{}};
  const plan = classifyAndPlan(probe);
  args.jobLog(plan.reason || "");
  if (!plan.process) {{
    const reason = String(plan.reason || "");
    const skip = reason.includes("already a fleet encode");
    return {{
      outputFileObj: args.inputFileObj,
      outputNumber: skip ? 2 : 3,
      variables: args.variables,
    }};
  }}
  args.variables.fleetInputArgs = (plan.inputArgs || []).join(" ");
  args.variables.fleetOutputArgs = (plan.outputArgs || []).join(" ");
  return {{
    outputFileObj: args.inputFileObj,
    outputNumber: 1,
    variables: args.variables,
  }};
}};
"""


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
        # insert / update / removeOne often return an empty 200 body.
        if not body.strip():
            return None
        return json.loads(body)


def _wait_api(base: str, api_key: str, tries: int = 30) -> None:
    last = ""
    for _ in range(tries):
        try:
            _post(base, api_key, {"collection": "FlowsJSONDB", "mode": "getAll"})
            return
        except Exception as err:  # noqa: BLE001 - retry until Tdarr answers
            last = str(err)
            time.sleep(2)
    raise SystemExit(f"Tdarr API not ready: {last}")


def _assert_flow_contract(flow: dict) -> None:
    plugins = {p["id"]: p for p in flow["flowPlugins"]}
    required = {
        "fInput",
        "fHw",
        "fNoGpu",
        "fClassify",
        "fBackup",
        "fEncode",
        "fMkv",
        "fDuration",
        "fHealth",
        "fSize",
        "fAudio",
        "fPerms",
        "fReplace",
        "fRadarr",
        "fSonarr",
        "fSkip",
        "fRefuse",
    }
    missing = sorted(required - set(plugins))
    if missing:
        raise SystemExit(f"flow missing plugins: {missing}")
    for plugin in flow["flowPlugins"]:
        name = plugin.get("pluginName")
        if name in FORBIDDEN_PLUGINS:
            raise SystemExit(f"flow must not use {name}")
    edges = {(e["source"], e["sourceHandle"], e["target"]) for e in flow["flowEdges"]}
    want = {
        ("fHw", "1", "fClassify"),
        ("fHw", "2", "fNoGpu"),
        ("fClassify", "1", "fBackup"),
        ("fClassify", "2", "fSkip"),
        ("fClassify", "3", "fRefuse"),
        ("fBackup", "1", "fEncode"),
        ("fEncode", "1", "fMkv"),
        ("fAudio", "2", "fPerms"),
        ("fAudio", "3", "fPerms"),
        ("fPerms", "1", "fReplace"),
    }
    missing_edges = sorted(want - edges)
    if missing_edges:
        raise SystemExit(f"flow missing edges: {missing_edges}")
    size = (plugins["fSize"].get("inputsDB") or {}).get("lessThan")
    if float(size) <= 100:
        raise SystemExit("size lessThan must allow equality ( > 100 )")


def _build_flow(
    template: dict,
    classify_src: str,
    encode_src: str,
    radarr_key: str,
    sonarr_key: str,
) -> dict:
    flow = json.loads(json.dumps(template))
    classify_code = _wrap_classify(classify_src)
    for plugin in flow["flowPlugins"]:
        inputs = plugin.get("inputsDB") or {}
        if inputs.get("code") == "__FLEET_CLASSIFY_CODE__":
            inputs["code"] = classify_code
        if inputs.get("code") == "__FLEET_ENCODE_CODE__":
            inputs["code"] = encode_src
        if inputs.get("arr_api_key") == "__RADARR_API_KEY__":
            inputs["arr_api_key"] = radarr_key
        if inputs.get("arr_api_key") == "__SONARR_API_KEY__":
            inputs["arr_api_key"] = sonarr_key
        plugin["inputsDB"] = inputs
    dumped = json.dumps(flow)
    for needle in (
        "__FLEET_CLASSIFY_CODE__",
        "__FLEET_ENCODE_CODE__",
        "__RADARR_API_KEY__",
        "__SONARR_API_KEY__",
    ):
        if needle in dumped:
            raise SystemExit(f"unresolved placeholder {needle}")
    if CLASSIC_PLUGIN in dumped:
        raise SystemExit("flow must not reference the classic plugin")
    _assert_flow_contract(flow)
    return flow


def _comparable_flow(flow: dict) -> str:
    # Stable enough for change detection; ignore injection noise by hashing
    # the structure with keys redacted.
    copy = json.loads(json.dumps(flow))
    for plugin in copy.get("flowPlugins") or []:
        inputs = plugin.get("inputsDB") or {}
        if "arr_api_key" in inputs:
            inputs["arr_api_key"] = "<redacted>"
        if "code" in inputs:
            inputs["code"] = f"<code:{len(inputs['code'])}>"
        plugin["inputsDB"] = inputs
    return json.dumps(copy, sort_keys=True)


def _upsert_flow(base: str, api_key: str, flow: dict) -> bool:
    existing = _post(base, api_key, {"collection": "FlowsJSONDB", "mode": "getAll"})
    if not isinstance(existing, list):
        raise SystemExit(f"unexpected FlowsJSONDB response: {existing!r}")
    found = next((row for row in existing if row.get("_id") == FLOW_ID), None)
    if found is None:
        _post(
            base,
            api_key,
            {
                "collection": "FlowsJSONDB",
                "mode": "insert",
                "docID": FLOW_ID,
                "obj": flow,
            },
        )
        print(f"inserted flow {FLOW_ID}")
        return True
    if _comparable_flow(found) == _comparable_flow(flow):
        print(f"flow {FLOW_ID} unchanged")
        return False
    _post(
        base,
        api_key,
        {
            "collection": "FlowsJSONDB",
            "mode": "update",
            "docID": FLOW_ID,
            "obj": flow,
        },
    )
    print(f"updated flow {FLOW_ID}")
    return True


def _attach_movies(base: str, api_key: str) -> bool:
    libs = _post(base, api_key, {"collection": "LibrarySettingsJSONDB", "mode": "getAll"})
    if not isinstance(libs, list):
        raise SystemExit(f"unexpected LibrarySettingsJSONDB response: {libs!r}")
    movies = next((row for row in libs if row.get("name") == MOVIES_NAME), None)
    if movies is None:
        raise SystemExit(f"no library named {MOVIES_NAME}")
    classic = [
        p.get("id")
        for p in (movies.get("pluginIDs") or [])
        if p.get("id") == CLASSIC_PLUGIN
    ]
    decision = dict(movies.get("decisionMaker") or {})
    already = (
        movies.get("flowId") == FLOW_ID
        and decision.get("settingsFlows") is True
        and decision.get("settingsPlugin") is False
        and not (movies.get("pluginIDs") or [])
        and movies.get("cache") == MOVIES_CACHE
    )
    if already:
        print(f"Movies already on {FLOW_ID} with cache={MOVIES_CACHE}")
        return False
    decision["settingsFlows"] = True
    decision["settingsPlugin"] = False
    patch = {
        "flowId": FLOW_ID,
        "decisionMaker": decision,
        "pluginIDs": [],
        "cache": MOVIES_CACHE,
    }
    _post(
        base,
        api_key,
        {
            "collection": "LibrarySettingsJSONDB",
            "mode": "update",
            "docID": movies["_id"],
            "obj": patch,
        },
    )
    print(
        f"attached {FLOW_ID} to {MOVIES_NAME} ({movies['_id']});"
        f" cache={MOVIES_CACHE}; cleared classic={bool(classic)}"
    )
    return True


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tdarr-base", default="http://127.0.0.1:8265")
    parser.add_argument(
        "--node-config",
        type=Path,
        default=Path("/mnt/nfs/media/arr-stack/tdarr/configs/Tdarr_Node_Config.json"),
    )
    parser.add_argument(
        "--flow-json",
        type=Path,
        required=True,
    )
    parser.add_argument(
        "--classify-js",
        type=Path,
        required=True,
    )
    parser.add_argument(
        "--encode-js",
        type=Path,
        required=True,
    )
    parser.add_argument(
        "--radarr-config",
        type=Path,
        default=Path("/mnt/nfs/media/arr-stack/radarr/.config/Radarr/config.xml"),
    )
    parser.add_argument(
        "--sonarr-config",
        type=Path,
        default=Path("/mnt/nfs/media/arr-stack/sonarr/.config/NzbDrone/config.xml"),
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Build the flow and print plugin names only",
    )
    args = parser.parse_args(argv)

    template = json.loads(_read_text(args.flow_json))
    classify_src = _read_text(args.classify_js)
    encode_src = _read_text(args.encode_js)
    radarr_key = _api_key_from_xml(args.radarr_config)
    sonarr_key = _api_key_from_xml(args.sonarr_config)
    flow = _build_flow(template, classify_src, encode_src, radarr_key, sonarr_key)

    if args.dry_run:
        names = [p.get("name") for p in flow["flowPlugins"]]
        print("dry-run ok plugins:", ", ".join(names))
        print("classify bytes", len(json.dumps(flow)))
        return 0

    api_key = _tdarr_key(args.node_config)
    _wait_api(args.tdarr_base, api_key)
    changed_flow = _upsert_flow(args.tdarr_base, api_key, flow)
    changed_lib = _attach_movies(args.tdarr_base, api_key)
    if changed_flow or changed_lib:
        print("attach changed=yes")
    else:
        print("attach changed=no")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except urllib.error.HTTPError as err:
        sys.stderr.write(f"Tdarr HTTP {err.code}\n")
        raise
