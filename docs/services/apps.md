# Other apps

In the [proxmox container](proxmox-container.md). Databases are the
container's [Postgres](postgres.md); logins are Keycloak OIDC.

| App | Port | Public name | Data |
|---|---|---|---|
| Immich (+ ML) | 2283 / 3003, metrics 8091 / 8092 | `immich` | `/mnt/nfs/immich/photos` (`hdd/photos`) with its `thumbs` and `encoded-video` on `ssd/immich/*`, `/mnt/nfs/immich/model-cache` (`ssd/immich/model-cache`), owned by `immich`; DB `immich` (needs `vector`/`vchord`); local Redis; our package (`packages/immich`) |
| Vaultwarden | 8222 | `vaultwarden` | DB `vaultwarden`; attachments and keys in `/var/lib/vaultwarden` |
| Vikunja | 3456 | `tasks` | DB `vikunja`; no Redis (one instance); files in `/var/lib/vikunja/files` |
| WriteFreely | 8098 | `blog` | SQLite, keys and `config.ini` in `/var/lib/writefreely` (`ssd/writefreely`) |
| Invidious | 3800, companion 8282 | `invidious` (forward-auth) | see [invidious.md](invidious.md) |
| Pinchflat | 8945 | `pinchflat` (forward-auth) | see [pinchflat.md](pinchflat.md) |
| Mealie | 9925 | `mealie` (forward-auth) | see [mealie.md](mealie.md) |
| Invoices | 8101 | `invoices` (forward-auth) | see [invoices.md](invoices.md) |
| Actual | 5006 | `budget` (forward-auth) | `/var/lib/actual` |
| rustfin | 8097, metrics 9712 | `rustfin` | DB `rustfin`; movies read-only; HLS segments in `/var/cache/rustfin/hls` (`ssd/rustfin-cache`: 64 GiB cap, 100 GiB quota, not snapshotted, emptied at every start); built from source in `services/rustfin.nix` |

Gotchas:
- Immich ML (OpenVINO) and rustfin (VAAPI) use the iGPU; both need `/dev/dri`'s gids
  ([proxmox-container.md](proxmox-container.md)). rustfin falls back to libx264 on a failed start.
- Immich's edge has no health check (see [caddy.md](caddy.md)). Its integrity page: deleting a "missing" report trashes the photo; an "untracked" file can be the only copy.
- Vaultwarden `/admin` is tailnet-only at the edge; there is no failover.
- Vikunja's `/login` jumps to Keycloak (but right after a logout). CalDAV needs an API token.
- rustfin: Keycloak group `rustfin user` lets a person in, `rustfin admin` makes
  them an administrator; TVs and phones use Quick Connect from a Keycloak session.
  Password sign-in (seed `alex`) only from the tailnet: `http://proxmox:8097`.
  Keycloak client: redirect `https://rustfin.alexmayers.co.za/sso/OID/redirect/keycloak`,
  back-channel logout `http://127.0.0.1:8097/sso/OID/backchannel/keycloak`.
- WriteFreely: the edge sends `/login` to `/oauth/generic`; only an account linked
  to a Keycloak user (`oauth_users`) signs in: registration is closed.
