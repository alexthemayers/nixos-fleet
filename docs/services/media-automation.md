# Media automation (arr stack)

In the [proxmox container](proxmox-container.md), tailnet only, no VPN.
Module: `services/media.nix`. Config and SQLite are local in
`/var/lib/<app>`; the library and downloads are the host's `hdd/media`, bound in at
`/mnt/nfs/media`; the apps write as group `media` (setgid dirs, umask 002).

| App | Port | Does |
|---|---|---|
| Prowlarr | 9696 | Public indexers, synced by tag: `tv` to Sonarr, `movies` to Radarr. Nyaa (anime) has both |
| FlareSolverr | 8191 | Cloudflare challenges for Prowlarr |
| Sonarr / Radarr | 8989 / 7878 | Grab, upgrade, rename into `series` / `movies`; write NFOs; notify Jellyfin. Daily 10:00, `arr-missing-search` blocklists week-old stalled grabs and searches the backlog |
| qBittorrent | 8081, 41666 | Downloads to `/mnt/nfs/media/downloads`. Bound to 192.168.3.100; the router forwards 41666 TCP/UDP here (set by hand) |
| Bazarr | 6767 | External English `.srt` from no-account providers; ignores PGS tracks |
| Tdarr | 8265, 8266 | Fleet AV1 flow: re-encodes Movies in place on the iGPU, 00:00–07:00 only (heat) |

Gotchas:
- Cloudflare-fronted indexers (1337x, Torrent Downloads, EZTV) beat FlareSolverr;
  removed 2026-12-07. A disabled indexer makes Prowlarr answer 429.
- English only: `Not English` scores -10000, except in `Ultra-HD (anime)` and
  `Anime (SD era)` (long anime); they score `Foreign subs` (FR/IT tags) -10000.
  Put every non-English original on one (untagged = original). Radarr takes 1080p.
- Netflix numbers One Piece's seasons unlike TVDB, so its packs never import:
  custom format `Netflix` scores -10000 in both anime profiles. (A release
  profile with `NF` as a must-not-contain term let a pack through, 2026-12-09.)
- qBittorrent's DHT needs the host's raised UDP buffers (`roles/nixos_container`).
- Tdarr: state `/var/lib/tdarr`, cache `/mnt/nfs/tdarr-cache` (`ssd/tdarr-cache`,
  never snapshotted). Both set in Tdarr's database (library and flow), not
  the repo. Originals are replaced in place: hdd/media's 23:30 snapshot keeps
  each for 7 days. Two GPU workers, one per iGPU video engine.
- `arr-stack/tdarr` must stay `tdarr:media`: the old guest's uid broke every job.
