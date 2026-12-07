# Other apps

In the [proxmox container](proxmox-container.md). Databases are on
`xcloud-postgres` via PgBouncer; logins are Keycloak OIDC.

| App | Port | Public name | Data |
|---|---|---|---|
| Immich (+ ML) | 2283 / 3003, metrics 8091 / 8092 | `immich` | `/mnt/nfs/immich/photos` (`hdd/photos`), `/mnt/nfs/immich/model-cache` (`ssd/immich/model-cache`), owned by `immich`; DB `immich` (needs `vector`/`vchord`); local Redis |
| Vaultwarden | 8222 | `vaultwarden` | DB `vaultwarden`; attachments and keys in `/var/lib/vaultwarden` |
| Vikunja | 3456 | `tasks` | DB `vikunja`; Redis `xcloud-postgres:6380`; files in `/var/lib/vikunja/files` |
| Actual | 5006 | `budget` (forward-auth) | `/var/lib/actual` |
| rustfin | 8097 | none (tailnet, `http://proxmox:8097`) | DB `rustfin`; movies read-only; built from source in `services/rustfin.nix` |

Gotchas:
- Immich machine learning runs on the iGPU through OpenVINO (nixpkgs'
  onnxruntime has it on Linux). It needs `/dev/dri`'s gids
  ([proxmox-container.md](proxmox-container.md)).
- Immich's edge has no health check (see [caddy.md](caddy.md)).
- Vaultwarden `/admin` is tailnet-only at the edge; there is no failover.
- rustfin's Keycloak client must allow the redirect `http://proxmox:8097/*`.
