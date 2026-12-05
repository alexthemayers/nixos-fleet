# Other apps

In the [proxmox container](proxmox-container.md). Databases are on
`xcloud-postgres` via PgBouncer; logins are Keycloak OIDC.

| App | Port | Public name | Data |
|---|---|---|---|
| Immich (+ ML) | 2283 / 3003 | `immich` | NFS `/mnt/nfs/immich/photos`, `/mnt/nfs/immich/model-cache`; DB `immich` (needs `vector`/`vchord`); local Redis |
| Vaultwarden | 8222 | `vaultwarden` | DB `vaultwarden`; attachments and keys in `/var/lib/vaultwarden` |
| Vikunja | 3456 | `tasks` | DB `vikunja`; Redis `xcloud-postgres:6380`; files in `/var/lib/vikunja/files` |
| Actual | 5006 | `budget` (forward-auth) | `/var/lib/actual` |
| rustfin | 8097 | none (tailnet, `http://proxmox:8097`) | DB `rustfin`; movies read-only; built from source in `services/rustfin.nix` |

Gotchas:
- Immich machine learning runs on the CPU (nixpkgs ships no OpenVINO
  build). We want OpenVINO on the iGPU back later; the old guest ran the
  `-openvino` image.
- Immich's edge has no health check (see [caddy.md](caddy.md)).
- Vaultwarden `/admin` is tailnet-only at the edge; there is no failover.
- rustfin's Keycloak client must allow the redirect `http://proxmox:8097/*`.
- Paperless's database and Redis (`:6381`) still exist on `xcloud-postgres`
  until it is decommissioned.
