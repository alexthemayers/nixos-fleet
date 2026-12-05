# Media automation (arr stack)

All on `proxmox-applications-debian`, tailnet only, no VPN. State on NFS under
`/mnt/nfs/media/arr-stack/<app>`. Group `media` (gid 3000) owns the library;
each app has a fixed uid (`roles/apps/defaults/main.yml`).

| App | Port | Does |
|---|---|---|
| Prowlarr | 9696 | Indexers, synced to Sonarr/Radarr |
| FlareSolverr | 8191 | Cloudflare challenges for Prowlarr |
| Sonarr / Radarr | 8989 / 7878 | Grab, upgrade, rename into `series` / `movies`; write NFOs; notify Jellyfin |
| qBittorrent | 8081, UDP 41666 | Downloads to `/mnt/nfs/media/downloads` |
| Bazarr | 6767 | External `.srt` subtitles; ignores PGS tracks |
| Tdarr | 8265 | Re-encodes Movies to AV1 + Opus on the iGPU (spec: `scripts/media_optimize_plan.py`). Being dropped in the NixOS move |

Gotchas:
- qBittorrent's DHT socket buffer was the cause of
  `TailscaleNodeUDPBufferErrors` on this guest; don't lower it.
- Tdarr pause state and worker counts are set in its UI, not in code.
- Tdarr's node runs with a patched run script (no `s6-setuidgid`, so it keeps
  the `render` group). Re-check it on every image bump.
