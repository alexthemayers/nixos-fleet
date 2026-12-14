# Other apps

In the [proxmox container](proxmox-container.md). Databases are the
container's [Postgres](postgres.md); logins are Keycloak OIDC.

| App | Port | Public name | Data |
|---|---|---|---|
| Immich (+ ML) | 2283 / 3003, metrics 8091 / 8092 | `immich` | `/mnt/nfs/immich/photos` (`hdd/photos`) with its `thumbs` and `encoded-video` on `ssd/immich/*`, `/mnt/nfs/immich/model-cache` (`ssd/immich/model-cache`), owned by `immich`; DB `immich` (needs `vector`/`vchord`); local Redis |
| Vaultwarden | 8222 | `vaultwarden` | DB `vaultwarden`; attachments and keys in `/var/lib/vaultwarden` |
| Vikunja | 3456 | `tasks` | DB `vikunja`; no Redis (one instance); files in `/var/lib/vikunja/files` |
| WriteFreely | 8098 | `blog` | SQLite, keys and `config.ini` in `/var/lib/writefreely` (state-backup) |
| Invidious | 3800, companion 8282 | `invidious` (forward-auth) | see [invidious.md](invidious.md) |
| Pinchflat | 8945 | `pinchflat` (forward-auth) | see [pinchflat.md](pinchflat.md) |
| Mealie | 9925 | `mealie` (forward-auth) | see [mealie.md](mealie.md) |
| Actual | 5006 | `budget` (forward-auth) | `/var/lib/actual` |
| rustfin | 8097 | `rustfin` | DB `rustfin`; movies read-only; built from source in `services/rustfin.nix` |

Gotchas:
- Immich machine learning runs on the iGPU through OpenVINO (nixpkgs'
  onnxruntime has it on Linux). It needs `/dev/dri`'s gids
  ([proxmox-container.md](proxmox-container.md)).
- Immich's edge has no health check (see [caddy.md](caddy.md)).
- Vaultwarden `/admin` is tailnet-only at the edge; there is no failover.
- Vikunja has no local login, so `/login` jumps to Keycloak; right after a
  logout it shows the page instead. CalDAV clients need an API token.
- rustfin: Keycloak group `rustfin user` lets a person in, `rustfin admin` makes them
  an administrator. Password sign-in (seed `alex`) works only from the tailnet:
  `http://proxmox:8097`. The Keycloak client's redirect is
  `https://rustfin.alexmayers.co.za/sso/OID/redirect/keycloak` and its
  back-channel logout `http://127.0.0.1:8097/sso/OID/backchannel/keycloak`.
  TVs and phones sign in with Quick Connect from a Keycloak session.
- WriteFreely: password login is off; the edge sends `/login` to
  `/oauth/generic`. Only a WriteFreely account linked to a Keycloak user
  (row in `oauth_users`) can sign in: registration is closed.
