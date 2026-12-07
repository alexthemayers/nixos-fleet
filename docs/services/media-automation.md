# Media automation (arr stack)

In the [proxmox container](proxmox-container.md), tailnet only, no VPN.
Module: `services/media.nix`. Config and SQLite are local in
`/var/lib/<app>`; the library and downloads are the host's `hdd/media`, bound in at
`/mnt/nfs/media`; the apps write as group `media` (setgid dirs, umask 002).

| App | Port | Does |
|---|---|---|
| Prowlarr | 9696 | Indexers, synced to Sonarr/Radarr |
| FlareSolverr | 8191 | Cloudflare challenges for Prowlarr |
| Sonarr / Radarr | 8989 / 7878 | Grab, upgrade, rename into `series` / `movies`; write NFOs; notify Jellyfin |
| qBittorrent | 8081, UDP 41666 | Downloads to `/mnt/nfs/media/downloads` |
| Bazarr | 6767 | External `.srt` subtitles; ignores PGS tracks |
| Tdarr | 8265, 8266 | Fleet AV1 flow: re-encodes Movies in place on the iGPU, 00:00–07:00 only (heat) |

Gotchas:
- qBittorrent's DHT socket needs the host's raised UDP buffers
  (`roles/nixos_container`); without them `TailscaleNodeUDPBufferErrors`
  fires.
- Tdarr's state is `/var/lib/tdarr`; its transcode cache is
  `/mnt/nfs/media/.tdarr-cache`. The flow copies each original to
  `/mnt/nfs/media/arr-stack/tdarr/backup` before replacing it; tmpfiles deletes
  copies older than 2 days (snapshots keep them a week more).
- `arr-stack/tdarr` must stay `tdarr:media`: owned by the old guest's uid,
  every job failed on `mkdir` of the backup folder (2026-12-07).
