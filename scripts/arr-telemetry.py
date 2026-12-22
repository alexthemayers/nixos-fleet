"""Sonarr, Radarr and Lidarr problems that exportarr can't show, as metrics.

Usenet downloads that finished but still wait to be imported, queued downloads
that match nothing in the library (its series was deleted), and releases
grabbed again and again. Runs in the proxmox container every hour
(services/media.nix). API keys come from the apps' own config.xml, handed over
as systemd credentials. If an app doesn't answer, the run fails and the old
file stays: ArrTelemetryStale fires when that lasts.
"""

import json
import os
import re
import urllib.request
from collections import defaultdict
from datetime import datetime, timedelta, timezone

OUT = "/var/lib/prometheus-node-exporter/arr.prom"
PAGE = 1000
# app: port, API version, and the id a grab is for
APPS = {
    "sonarr": (8989, "v3", "episodeId"),
    "radarr": (7878, "v3", "movieId"),
    "lidarr": (8686, "v1", "albumId"),
}


def fetch(app, path):
    port, version, _ = APPS[app]
    with open(os.path.join(os.environ["CREDENTIALS_DIRECTORY"], f"{app}.xml")) as f:
        key = re.search("<ApiKey>(.*)</ApiKey>", f.read())[1]
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/{version}/{path}", headers={"X-Api-Key": key})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.load(resp)


def waiting_imports(app):
    """Names of finished Usenet downloads still in the queue: an import takes
    minutes and removes them. ArrImportStuck reads torrents from qBittorrent."""
    queue = fetch(app, "queue?pageSize=5000&status=completed")
    # Lidarr ignores the status filter.
    return {r["title"] for r in queue["records"]
            if r["status"] == "completed" and "usenet" in r["protocol"].lower()}


def repeated_grabs(app):
    """Releases grabbed 3 or more times in 7 days for the same item, the last
    time within a day: so one that stopped drops out."""
    now = datetime.now(timezone.utc)
    downloads = defaultdict(dict)
    page, recent = 1, [None] * PAGE
    while len(recent) == PAGE:
        history = fetch(app, f"history?page={page}&pageSize={PAGE}&eventType=1&sortKey=date&sortDirection=descending")
        recent = [g for g in history["records"] if datetime.fromisoformat(g["date"]) > now - timedelta(days=7)]
        for g in recent:
            downloads[(g[APPS[app][2]], g["sourceTitle"])][g.get("downloadId")] = datetime.fromisoformat(g["date"])
        page += 1
    return {title: len(dates) for (_, title), dates in downloads.items()  # a season pack: once
            if len(dates) >= 3 and max(dates.values()) > now - timedelta(days=1)}


def series(name, app, title, value):
    title = title.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")
    return f'{name}{{service="{app}",name="{title}"}} {value}'


def main():
    waiting, orphans, repeats = [], [], []
    for app in APPS:
        waiting += [series("arr_usenet_import_waiting", app, t, 1) for t in sorted(waiting_imports(app))]
        orphans.append(f'arr_queue_orphans{{service="{app}"}} {fetch(app, "queue/status")["unknownCount"]}')
        repeats += [series("arr_repeated_grabs", app, t, n) for t, n in sorted(repeated_grabs(app).items())]
    lines = [
        "# HELP arr_usenet_import_waiting Finished Usenet downloads not imported yet",
        "# TYPE arr_usenet_import_waiting gauge",
        *waiting,
        "# HELP arr_queue_orphans Queued downloads that match nothing in the app's library",
        "# TYPE arr_queue_orphans gauge",
        *orphans,
        "# HELP arr_repeated_grabs Times a release was grabbed for the same item in 7 days (from 3, last grab within a day)",
        "# TYPE arr_repeated_grabs gauge",
        *repeats,
    ]
    tmp = f"{OUT}.tmp.{os.getpid()}"
    with open(tmp, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, OUT)


if __name__ == "__main__":
    main()
