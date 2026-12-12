# Media automation (arr stack)

[Proxmox container](proxmox-container.md), no VPN, `services/media.nix`. State
in `/var/lib/<app>`; `hdd/media` at `/mnt/nfs/media`, group `media` (setgid,
umask 002). Sonarr, Radarr, Bazarr, Tdarr: public behind forward-auth
(`<app> reader|editor|admin`); their own login is off (tailnet: open).

| App | Port | Does |
|---|---|---|
| Prowlarr | 9696 | Public indexers, synced by tag: `tv` to Sonarr, `movies` to Radarr. Nyaa (anime) has both |
| FlareSolverr | 8191 | Cloudflare challenges for Prowlarr |
| Sonarr / Radarr | 8989 / 7878 | Grab, upgrade, rename into `series` / `movies`; write NFOs; notify Jellyfin. Daily 10:00, `arr-missing-search` blocklists week-old stalled grabs and searches the backlog |
| qBittorrent | 8081, 41666 | Downloads to `/mnt/nfs/media/downloads`. Bound to 192.168.3.100; the router forwards 41666 TCP/UDP here (set by hand) |
| Bazarr | 6767 | External English `.srt` from no-account providers; ignores PGS tracks |
| Tdarr | 8265, 8266 | Fleet AV1 flow: re-encodes Movies, then Series (largest first), in place on the iGPU, 00:00–07:00 only (heat). Not `anime` |

Gotchas:
- Cloudflare-fronted indexers (1337x, Torrent Downloads, EZTV) beat FlareSolverr;
  removed 2026-12-07. A disabled indexer makes Prowlarr answer 429.
- English only: `Not English` scores -10000, except in `Ultra-HD (anime)` and
  `Anime (SD era)` (long anime); they score `Foreign subs` (FR/IT tags) -10000.
  Put every non-English original on one (untagged = original). Radarr takes 1080p.
- Netflix numbers One Piece's seasons unlike TVDB: custom format `Netflix`
  scores -10000 in both anime profiles (a release profile let a pack through).
- qBittorrent's DHT needs the host's raised UDP buffers (`roles/nixos_container`).
- Tdarr: cache `ssd/tdarr-cache` (setgid `media`, unsnapshotted); library and
  flow live in its database. It can't chown (files end `tdarr:media`); an
  encode not smaller than the original keeps it. Originals are replaced in
  place (the 23:30 snapshot keeps them 7 days). One English audio track is
  kept (dubs and commentary go); files below 720p are skipped.
