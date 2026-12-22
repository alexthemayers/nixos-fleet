# Jellyfin (`jellyfin.alexmayers.co.za`)

[Proxmox container](proxmox-container.md), `:8096`, iGPU (Quick Sync, OpenCL for
HDR→SDR). Module and managed files: `services/jellyfin/`.

| Data | Where |
|---|---|
| Config, `library.db`, users, plugins, metadata | `/var/lib/jellyfin` (local) |
| Transcode cache | `/var/cache/jellyfin` (local, disposable) |
| Media | `/mnt/nfs/media` (`hdd/media`, read via group `media`): `anime`, `movies`, `documentaries`, `music`, `series` |

- **Managed files:** every start copies `services/jellyfin/` over
  `/var/lib/jellyfin`, so UI edits to those files don't survive a restart.
- **SSO:** SSO-Auth plugin, Keycloak `roles` claim (`jellyfin:read`, admin =
  group `jellyfin admin`). Users have `InvalidAuthProvider`, so password
  login always fails (one left on `DefaultAuthenticationProvider` logs in with
  an empty password). The login page hides the password form (`branding.xml`) and
  a patched jellyfin-web skips it once per tab. New SSO users exist only on the server until merged:
  `ssh -p 2222 root@proxmox cat /var/lib/jellyfin/plugins/configurations/SSO-Auth.xml | scripts/merge_jellyfin_sso_links.py services/jellyfin/plugins/configurations/SSO-Auth.xml -`,
  then commit.
- **Metadata:** Radarr/Sonarr write NFOs and notify Jellyfin; Anime and Documentaries
  keep hand-made sidecar NFOs. Never "Replace all metadata" on a library.

Gotchas:
- The database holds paths from the old guest (`/config/...`,
  `/mnt/nfs/jellyfin/config/...`). The unit binds `/var/lib/jellyfin` at both.
- A `MemoryHigh` below ~1.5 GiB throttled 4K HDR transcodes.
- `jellyfin/api_key` (media-telemetry) is made in Jellyfin, API Keys: remake it after a DB restore.
- `KnownProxies` is rendered at start from `xcloud-caddy`'s address.
- `/metrics` answers local addresses only: Prometheus uses `127.0.0.1:8096`.
- `logging.json` is merged key by key over Jellyfin's default: a plain `Console` sink there
  inherits the default's `outputTemplate`, which beats the JSON `formatter`. Hence the `Logger` wrapper.
