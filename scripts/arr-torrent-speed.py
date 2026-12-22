"""Blocklist slow torrents so the arr apps grab another release.

Runs every 5 minutes. qBittorrent downloads 20 torrents at a time; one that
averages under 150 KB/s for three runs in a row (15 minutes of its turn) is
removed with its files, blocklisted in its app, and the app searches again.
One over 80% done gets two hours; one the tracker reports no seeders for goes
after two runs. Queued or paused torrents are not measured, and nothing is
while the internet is down. A Lidarr album that fails to import (no close
MusicBrainz match) is removed and blocklisted the same way.
"""

import json
import re
import socket
import time
import urllib.error
import urllib.request
from pathlib import Path

MIN_RATE = 150_000  # bytes/s; 20 torrents share what SABnzbd leaves
SLOW_RUNS = 3
SLOW_RUNS_NEARLY_DONE = 24
SLOW_RUNS_NO_SEEDERS = 2
ACTIVE = {"downloading", "stalledDL", "metaDL", "forcedDL", "forcedMetaDL"}
STATE = Path("/var/lib/arr-torrent-speed/state.json")
QBIT = "http://127.0.0.1:8081/api/v2"
APPS = {
    "sonarr": (8989, "v3", "/var/lib/sonarr/.config/NzbDrone/config.xml"),
    "radarr": (7878, "v3", "/var/lib/radarr/.config/Radarr/config.xml"),
    "lidarr": (8686, "v1", "/var/lib/lidarr/.config/Lidarr/config.xml"),
}


def get(url, headers=None, method="GET", body=None):
    req = urllib.request.Request(url, method=method, headers=headers or {},
                                 data=json.dumps(body).encode() if body is not None else None)
    with urllib.request.urlopen(req, timeout=120) as r:
        data = r.read()
        return json.loads(data) if data else None


def online():
    try:
        socket.create_connection(("1.1.1.1", 443), timeout=10).close()
        return True
    except OSError:
        return False


def blocklist(app, base, hdr, ids):
    """Remove queue items with their files; the app searches again."""
    try:
        get(f"{base}/queue/bulk?removeFromClient=true&blocklist=true&skipRedownload=false",
            hdr, "DELETE", {"ids": ids})
        return True
    except urllib.error.HTTPError as e:
        # Sonarr sometimes lists two queue items under one id and refuses.
        print(f"{app}: could not remove it: {e.read()[:200]!r}", flush=True)
        return False


def main():
    if not online():
        print("internet is down: not measuring", flush=True)
        STATE.unlink(missing_ok=True)
        return

    # hash -> (app, [queue ids]); a season pack is one hash, many queue ids
    owners = {}
    for app, (port, ver, conf) in APPS.items():
        key = re.search(r"<ApiKey>([^<]+)", Path(conf).read_text()).group(1)
        hdr = {"X-Api-Key": key, "Content-Type": "application/json"}
        base = f"http://127.0.0.1:{port}/api/{ver}"
        recs = get(f"{base}/queue?pageSize=10000", hdr)["records"]
        failed = [r["id"] for r in recs if app == "lidarr" and r.get("trackedDownloadState") == "importFailed"]
        if failed:
            print(f"lidarr: blocklisting {len(failed)} albums that failed to import", flush=True)
            blocklist(app, base, hdr, failed)
        for rec in recs:
            if rec["id"] in failed:
                continue
            if "torrent" in rec["protocol"].lower() and rec.get("downloadId"):
                owners.setdefault(rec["downloadId"].lower(), (app, base, hdr, []))[3].append(rec["id"])

    now = time.time()
    old = json.loads(STATE.read_text()) if STATE.exists() else {}
    new = {}
    for t in get(f"{QBIT}/torrents/info"):
        h = t["hash"].lower()
        if t["state"] not in ACTIVE:
            continue  # queued, paused or done: start measuring again next turn
        slow = 0
        if h in old:
            rate = (t["downloaded"] - old[h]["b"]) / max(now - old[h]["t"], 1)
            slow = old[h]["slow"] + 1 if rate < MIN_RATE else 0
        new[h] = {"t": now, "b": t["downloaded"], "slow": slow}
        limit = SLOW_RUNS
        if t["num_complete"] == 0:
            limit = SLOW_RUNS_NO_SEEDERS
        elif t["progress"] > 0.8:
            limit = SLOW_RUNS_NEARLY_DONE
        if slow >= limit and h in owners:
            app, base, hdr, ids = owners[h]
            print(f"{app}: blocklisting slow torrent ({slow} runs under 150 KB/s, "
                  f"{t['num_complete']} seeders, {t['progress']:.0%} done): {t['name']}", flush=True)
            if blocklist(app, base, hdr, sorted(set(ids))):
                new.pop(h)

    STATE.parent.mkdir(exist_ok=True)
    STATE.write_text(json.dumps(new))


main()
