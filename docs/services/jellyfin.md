# Jellyfin (`jellyfin.alexmayers.co.za`)

Runs in the [proxmox container](proxmox-container.md) on `:8096` with the iGPU
(Quick Sync, OpenCL for HDR→SDR). Module and managed files:
`services/jellyfin/`.

| Data | Where |
|---|---|
| Config, `library.db`, users, plugins, metadata | `/var/lib/jellyfin` (local) |
| Transcode cache | `/var/cache/jellyfin` (local, disposable) |
| Media | `/mnt/nfs/media` (`hdd/media`, read via group `media`): `anime`, `movies`, `documentaries`, `music`, `series` |

- **Managed files:** every start copies `services/jellyfin/` over
  `/var/lib/jellyfin`, so UI edits to those files don't survive a restart.
  Throttling stays on.
- **SSO:** SSO-Auth plugin, Keycloak `roles` claim (`jellyfin:read`, admin =
  group `jellyfin admin`). Users have `InvalidAuthProvider`, so password
  login always fails; sign in with SSO or Quick Connect. The web login page
  hides the password form (`config/branding.xml` CustomCss) and is skipped
  once per tab by a script in a patched jellyfin-web (`default.nix`). A user left on
  `DefaultAuthenticationProvider` with no password logs in with an empty one. New SSO users exist only on the server until merged:
  `ssh -p 2222 root@proxmox cat /var/lib/jellyfin/plugins/configurations/SSO-Auth.xml | scripts/merge_jellyfin_sso_links.py services/jellyfin/plugins/configurations/SSO-Auth.xml -`,
  then commit.
- **Metadata:** Radarr/Sonarr write NFOs and notify Jellyfin. Anime and
  Documentaries keep hand-made sidecar NFOs. Never "Replace all metadata" on
  a library.

Gotchas:
- The database holds paths from the old guest (`/config/...`,
  `/mnt/nfs/jellyfin/config/...`). The unit binds `/var/lib/jellyfin` at both.
- A `MemoryHigh` below ~1.5 GiB throttled 4K HDR transcodes.
- `jellyfin/api_key` (media-telemetry) is made in Jellyfin, API Keys: remake it after a DB restore.
- `KnownProxies` is rendered at start from `xcloud-caddy`'s address.
- `/metrics` answers local addresses only: Prometheus uses `127.0.0.1:8096`.
