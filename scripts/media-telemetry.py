"""Jellyfin playback and tdarr job metrics for node_exporter's textfile collector.

What Jellyfin is transcoding and why (its TranscodeReasons: the client can't
play the codec, the bitrate is over its limit, subtitles burned in), and
tdarr's totals, queues, space saved and video decisions. Neither app exports
these. Runs in the proxmox container every 30s (services/media-telemetry.nix);
the Jellyfin API key arrives as a systemd credential. Each source fails on its
own: its *_up metric goes to 0 and the other is still written.
"""

import io
import json
import os
import re
import sys
import time
import urllib.request
from collections import Counter

OUT = "/var/lib/prometheus-node-exporter/media.prom"
JELLYFIN = "http://127.0.0.1:8096"
TDARR = "http://127.0.0.1:8266"


def request(url, headers=None, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, headers=headers or {})
    if data is not None:
        req.add_header("Content-Type", "application/json")
    return urllib.request.urlopen(req, timeout=10)


def fetch(url, headers=None, body=None):
    with request(url, headers, body) as resp:
        return json.load(resp)


def fetch_each(url, body):
    """Yield a big JSON array's items one by one, never holding all of it."""
    decoder = json.JSONDecoder()
    with request(url, body=body) as resp:
        text = io.TextIOWrapper(resp, encoding="utf-8")
        buf = text.read(1 << 20).removeprefix("[")
        while True:
            buf = buf.lstrip(", \n")
            if buf.startswith("]"):
                return
            try:
                item, end = decoder.raw_decode(buf)
            except json.JSONDecodeError:  # the item goes on in the next chunk
                more = text.read(1 << 20)
                if not more:
                    raise
                buf += more
                continue
            yield item
            buf = buf[end:]


def label(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")


def series(name, labels, value):
    inner = ",".join(f'{k}="{label(v)}"' for k, v in labels.items())
    return f"{name}{{{inner}}} {value}" if inner else f"{name} {value}"


def jellyfin(lines):
    key_path = os.path.join(os.environ.get("CREDENTIALS_DIRECTORY", ""), "jellyfin-api-key")
    with open(key_path) as f:
        key = f.read().strip()
    sessions = fetch(f"{JELLYFIN}/Sessions?activeWithinSeconds=120",
                     {"Authorization": f'MediaBrowser Token="{key}"'})

    methods, transcodes, reasons = Counter(), Counter(), Counter()
    framerate = Counter()
    for s in sessions:
        if not s.get("NowPlayingItem"):
            continue
        methods[s.get("PlayState", {}).get("PlayMethod") or "Unknown"] += 1
        t = s.get("TranscodingInfo")
        if not t:
            continue
        video = "copy" if t.get("IsVideoDirect") else (t.get("VideoCodec") or "unknown")
        audio = "copy" if t.get("IsAudioDirect") else (t.get("AudioCodec") or "unknown")
        hw = t.get("HardwareAccelerationType") or "none"
        transcodes[(video, audio, hw)] += 1
        framerate[(video, hw)] += t.get("Framerate") or 0
        for r in t.get("TranscodeReasons") or ["None"]:
            reasons[r] += 1

    lines += [
        "# HELP jellyfin_playing_sessions Sessions playing something, by Jellyfin's PlayMethod",
        "# TYPE jellyfin_playing_sessions gauge",
    ]
    for m in ("DirectPlay", "DirectStream", "Transcode"):
        methods.setdefault(m, 0)
    lines += [series("jellyfin_playing_sessions", {"method": m}, n) for m, n in methods.items()]
    lines += [
        "# HELP jellyfin_transcodes Running transcodes by output video and audio codec (copy = passed through) and hardware acceleration",
        "# TYPE jellyfin_transcodes gauge",
    ]
    lines += [series("jellyfin_transcodes", {"video": v, "audio": a, "hw": h}, n)
              for (v, a, h), n in transcodes.items()]
    lines += [
        "# HELP jellyfin_transcode_framerate Frames per second the running transcodes produce",
        "# TYPE jellyfin_transcode_framerate gauge",
    ]
    lines += [series("jellyfin_transcode_framerate", {"video": v, "hw": h}, f)
              for (v, h), f in framerate.items()]
    lines += [
        "# HELP jellyfin_transcode_reasons Running transcodes by each reason Jellyfin gives for them",
        "# TYPE jellyfin_transcode_reasons gauge",
    ]
    lines += [series("jellyfin_transcode_reasons", {"reason": r}, n) for r, n in reasons.items()]


# tdarr's tables: 1-3 transcode waiting/done/error, 4-6 health check.
TDARR_TABLES = {
    "table1Count": ("transcode", "waiting"),
    "table2Count": ("transcode", "done"),
    "table3Count": ("transcode", "error"),
    "table4Count": ("health", "waiting"),
    "table5Count": ("health", "done"),
    "table6Count": ("health", "error"),
}


def tdarr(lines):
    stats = fetch(f"{TDARR}/api/v2/cruddb", body={
        "data": {"collection": "StatisticsJSONDB", "mode": "getById", "docID": "statistics"},
    })
    nodes = fetch(f"{TDARR}/api/v2/get-nodes")
    libraries = fetch(f"{TDARR}/api/v2/cruddb", body={"data": {"collection": "LibrarySettingsJSONDB", "mode": "getAll"}})
    # ~22 KB per file (49 MB for 2,200), so read one at a time.
    # Tdarr's own sizeDiff also counts outputs since deleted; a file Radarr
    # replaces goes back to Queued and drops out.
    files = fetch_each(f"{TDARR}/api/v2/cruddb", {"data": {"collection": "FileJSONDB", "mode": "getAll"}})
    before = after = 0.0
    decisions = Counter()
    for f in files:
        if f.get("TranscodeDecisionMaker") == "Transcode success":
            before += f.get("oldSize") or 0
            after += f.get("newSize") or 0
        note = (((f.get("ffProbeData") or {}).get("format") or {}).get("tags") or {}).get("FLEET_VIDEO")
        if note:
            decisions[re.sub(r"-\d+pct$", "", note)] += 1
    lines += [
        "# HELP tdarr_files Files in tdarr's library",
        "# TYPE tdarr_files gauge",
        series("tdarr_files", {}, stats.get("totalFileCount", 0)),
        "# HELP tdarr_transcodes_total Transcodes tdarr has finished",
        "# TYPE tdarr_transcodes_total counter",
        series("tdarr_transcodes_total", {}, stats.get("totalTranscodeCount", 0)),
        "# HELP tdarr_health_checks_total Health checks tdarr has finished",
        "# TYPE tdarr_health_checks_total counter",
        series("tdarr_health_checks_total", {}, stats.get("totalHealthCheckCount", 0)),
        "# HELP tdarr_transcoded_gigabytes Size of the library's transcoded files: original, and now",
        "# TYPE tdarr_transcoded_gigabytes gauge",
        series("tdarr_transcoded_gigabytes", {"size": "original"}, round(before, 2)),
        series("tdarr_transcoded_gigabytes", {"size": "now"}, round(after, 2)),
        "# HELP tdarr_video_decisions Files by the video plan's decision, their FLEET_VIDEO tag (docs/services/tdarr.md)",
        "# TYPE tdarr_video_decisions gauge",
    ]
    lines += [series("tdarr_video_decisions", {"decision": d}, n) for d, n in decisions.items()]
    lines += [
        "# HELP tdarr_queue_files Files per tdarr queue and state",
        "# TYPE tdarr_queue_files gauge",
    ]
    lines += [series("tdarr_queue_files", {"queue": q, "state": s}, stats.get(k, 0))
              for k, (q, s) in TDARR_TABLES.items()]
    lines += [
        "# HELP tdarr_workers Workers running on each tdarr node",
        "# TYPE tdarr_workers gauge",
    ]
    lines += [series("tdarr_workers", {"node": n.get("nodeName") or nid}, len(n.get("workers") or {}))
              for nid, n in nodes.items()]
    # Workers get a new random name per job: one series per node, not per worker.
    lines += [
        "# HELP tdarr_oldest_job_seconds How long the node's oldest running job has been on its file (0 = none)",
        "# TYPE tdarr_oldest_job_seconds gauge",
    ]
    now = time.time()
    for nid, n in nodes.items():
        starts = [(w.get("job") or {}).get("start") for w in (n.get("workers") or {}).values()]
        starts = [s for s in starts if s]
        lines.append(series("tdarr_oldest_job_seconds", {"node": n.get("nodeName") or nid},
                            round(now - min(starts) / 1000) if starts else 0))
    lines += [
        "# HELP tdarr_library_processing Whether tdarr processes the library's queue (0 = paused)",
        "# TYPE tdarr_library_processing gauge",
    ]
    lines += [series("tdarr_library_processing", {"library": lib.get("name") or lib.get("_id")},
                     int(bool(lib.get("processLibrary"))))
              for lib in libraries]


def main():
    lines, up = [], []
    for name, collect in (("jellyfin", jellyfin), ("tdarr", tdarr)):
        part = []
        try:
            collect(part)
            lines += part
            up.append(series("media_telemetry_up", {"source": name}, 1))
        except Exception as e:  # noqa: BLE001 - report and keep the other source
            print(f"{name}: {e}", file=sys.stderr)
            up.append(series("media_telemetry_up", {"source": name}, 0))
    # One metric's samples must be contiguous in the file.
    lines += ["# HELP media_telemetry_up Whether the source answered", "# TYPE media_telemetry_up gauge"] + up
    tmp = f"{OUT}.tmp.{os.getpid()}"
    with open(tmp, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, OUT)


if __name__ == "__main__":
    main()
