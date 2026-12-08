"""Jellyfin playback and tdarr job metrics for node_exporter's textfile collector.

What Jellyfin is transcoding and why (its TranscodeReasons: the client can't
play the codec, the bitrate is over its limit, subtitles burned in), and
tdarr's totals and queues. Neither app exports these. Runs in the proxmox
container every 30s (services/media-telemetry.nix); the Jellyfin API key
arrives as a systemd credential. Each source fails on its own: its *_up
metric goes to 0 and the other is still written.
"""

import json
import os
import sys
import urllib.request
from collections import Counter

OUT = "/var/lib/prometheus-node-exporter/media.prom"
JELLYFIN = "http://127.0.0.1:8096"
TDARR = "http://127.0.0.1:8266"


def fetch(url, headers=None, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, headers=headers or {})
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=10) as resp:
        return json.load(resp)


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
        "# HELP tdarr_space_saved_gigabytes Space tdarr's transcodes saved (its sizeDiff)",
        "# TYPE tdarr_space_saved_gigabytes gauge",
        series("tdarr_space_saved_gigabytes", {}, stats.get("sizeDiff", 0)),
        "# HELP tdarr_queue_files Files per tdarr queue and state",
        "# TYPE tdarr_queue_files gauge",
    ]
    lines += [series("tdarr_queue_files", {"queue": q, "state": s}, stats.get(k, 0))
              for k, (q, s) in TDARR_TABLES.items()]
    lines += [
        "# HELP tdarr_workers Workers running on each tdarr node (the node runs 00:00-07:00)",
        "# TYPE tdarr_workers gauge",
    ]
    lines += [series("tdarr_workers", {"node": n.get("nodeName") or nid}, len(n.get("workers") or {}))
              for nid, n in nodes.items()]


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
