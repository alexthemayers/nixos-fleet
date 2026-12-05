# Jellyfin (`jellyfin.alexmayers.co.za`)

Runs on `proxmox-applications-debian:8096` with the iGPU (QSV, OpenCL for
HDR→SDR). Config files in `roles/apps/files/jellyfin/`.

| Data | Where |
|---|---|
| Config, `library.db`, users, plugins | NFS `/mnt/ssd/jellyfin/config` (mounted **without** `async`), owned by uid 3000; don't chown |
| Transcode cache | NFS `/mnt/ssd/jellyfin/cache`; `CachePath` must stay `/var/cache/jellyfin` |
| Media | NFS `/mnt/hdd/media`: `anime`, `movies`, `documentaries`, `music`, `series` |

- **Managed XML:** the repo's XML is copied to `/run/jellyfin/live` and
  bind-mounted (writable) over the NFS files on every start, so UI edits to
  those files don't survive a restart. Throttling stays on.
- **SSO:** SSO-Auth plugin, Keycloak `roles` claim (`jellyfin:read`, admin =
  group `jellyfin admin`). The deploy merges CanonicalLinks from the server
  back into the repo file (`scripts/merge_jellyfin_sso_links.py`); commit the
  diff.
- **Metadata:** Radarr/Sonarr write NFOs and notify Jellyfin. Anime and
  Documentaries keep hand-made sidecar NFOs. Never "Replace all metadata" on
  a library.

Gotchas:
- A `MemoryHigh` below ~1.5 GiB throttled 4K HDR transcodes before the first
  segment.
- `KnownProxies` is rendered at start from `xcloud-caddy`'s address.
