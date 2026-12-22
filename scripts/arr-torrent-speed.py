"""Blocklist slow torrents so the arr apps grab another release.

Runs every minute. A torrent under 500 KB/s for five runs in a row (5 minutes
of its turn) is removed with its files, blocklisted in its app, and the app
searches again. One over 80% done gets 30 minutes; one the tracker reports no
seeders for goes after three. When under a quarter of them are fast, or they
fill the line, the fault is ours (a disk copy got ~35 healthy ones removed,
2026-12-22): all get 30. Each slow minute uses up its share of the limit that
holds in that minute, so minutes that were our fault stay cheap afterwards.
Queued or paused torrents are not measured, and nothing is while the internet
is down. A Lidarr album that fails to import (no close MusicBrainz match) is
removed and blocklisted the same way.
"""

import json
import re
import socket
import time
import urllib.error
import urllib.request
from pathlib import Path

MIN_RATE = 500_000  # bytes/s
LINE_FULL = 70_000_000  # bytes/s; the line is 1 Gbit/s, shared with SABnzbd
SLOW_RUNS = 5
SLOW_RUNS_PATIENT = 30
SLOW_RUNS_NO_SEEDERS = 3
MAX_GAP = 150  # seconds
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
    try:
        # Queued, paused and done ones are left out: measured from their next turn.
        torrents = {t["hash"].lower(): t for t in get(f"{QBIT}/torrents/info") if t["state"] in ACTIVE}
    except urllib.error.URLError as e:
        print(f"qBittorrent is not answering: {e}", flush=True)  # TargetDown alerts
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
    rates = {}
    for h, t in torrents.items():
        new[h] = {"t": now, "b": t["downloaded"], "slow": 0, "used": 0}
        # Not after a gap: the time qBittorrent or this job was down isn't slowness.
        if h in old and now - old[h]["t"] < MAX_GAP:
            rates[h] = (t["downloaded"] - old[h]["b"]) / max(now - old[h]["t"], 1)

    # Nearly all slow at once is our disk or line, not the torrents. On a full
    # line the fast ones starve the rest, and replacing those gains nothing.
    fast = sum(rate >= MIN_RATE for rate in rates.values())
    our_fault = fast < len(rates) / 4 or sum(rates.values()) > LINE_FULL

    for h, t in torrents.items():
        if rates.get(h, MIN_RATE) >= MIN_RATE:
            continue
        limit = SLOW_RUNS
        if t["num_complete"] == 0:
            limit = SLOW_RUNS_NO_SEEDERS
        elif t["progress"] > 0.8 or our_fault:
            limit = SLOW_RUNS_PATIENT
        slow = new[h]["slow"] = old[h]["slow"] + 1
        new[h]["used"] = old[h].get("used", 0) + 1 / limit
        if new[h]["used"] > 0.999 and h in owners:  # 30 * 1/30 is not quite 1
            app, base, hdr, ids = owners[h]
            print(f"{app}: blocklisting slow torrent ({slow} min under 500 KB/s, "
                  f"{t['num_complete']} seeders, {t['progress']:.0%} done, "
                  f"{fast} of {len(rates)} fast): {t['name']}", flush=True)
            if blocklist(app, base, hdr, sorted(set(ids))):
                new.pop(h)

    STATE.parent.mkdir(exist_ok=True)
    STATE.write_text(json.dumps(new))


main()
