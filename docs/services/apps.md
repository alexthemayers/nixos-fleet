# Other apps

All on `proxmox-applications-debian` as Podman units (see the
[guest doc](proxmox-applications-debian.md)). Databases are on
`xcloud-postgres` via PgBouncer; logins are Keycloak OIDC.

| App | Port | Public name | Data |
|---|---|---|---|
| Immich (+ ML) | 2283 / 3003 | `immich` | NFS `/mnt/hdd/photos`, `/mnt/ssd/immich/model-cache`; DB `immich` (needs `vector`/`vchord`); local Redis |
| Vaultwarden | 8222 | `vaultwarden` | DB `vaultwarden`; attachments in `/var/lib/vaultwarden` (root disk) |
| Vikunja | 3456 | `tasks` | DB `vikunja`; Redis `:6380`; files in `/etc/vikunja/files` (root disk) |
| Actual | 5006 | `budget` (forward-auth) | NFS `/mnt/ssd/actualbudget` |
| Paperless | 28981 | `paperless` (forward-auth) | NFS `/mnt/ssd/paperless`; DB `paperless`; Redis `:6381`. Being decommissioned |
| rustfin | 8097 | none (tailnet) | DB `rustfin`; movies read-only; image from `registry.alexmayers.co.za/ports/rustfin` |
| OpenArena | UDP 27960 | via Caddy L4 | NFS `/mnt/ssd/openarena`. Being dropped |
| Luanti | UDP 30000 | via Caddy L4 | NFS `/mnt/ssd/luanti`. Being dropped |

Gotchas:
- Immich ML runs on the CPU: OpenVINO on this Xe GPU failed to compile and
  500'd OCR and face jobs.
- Immich's edge has no health check (see [caddy.md](caddy.md)).
- Vaultwarden `/admin` is tailnet-only at the edge; there is no failover.
- Actual stays on OpenID even after a failed start.
