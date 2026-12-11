# Keycloak (`identity.alexmayers.co.za`)

Runs in the [proxmox container](proxmox-container.md) on `:7777` (health
`:9000`), one instance. Database `keycloak` in the container's Postgres
(`127.0.0.1:5432`: JDBC has no Unix socket). Realm
`master` is the live realm for every app's OIDC.

- **Admin console:** the edge refuses `/admin*` unless the source is
  `100.64.0.0/10`. From the laptop, pin `identity.alexmayers.co.za` to
  `tailscale ip -4 xcloud-caddy` in `/etc/hosts` (browser DoH off; `dig`
  ignores `/etc/hosts`), or use `ssh -D 1080` through a fleet node.
- **Admin:** `alex.mayers` (realm role `admin`), nobody else. Login theme
  `fleet` (`services/keycloak-theme`) is picked in the realm, not in Nix.
- **Access:** add a user to a group. Each group maps to one client role
  `<app>:<level>`; higher levels include lower ones. Groups:
  `jellyfin reader|admin`, `grafana reader|editor|admin`, `immich user`,
  `vikunja user`, `actual user`, `gitlab user`, `rustfin user`, `hermes`
  (shell), `sonarr|radarr|bazarr reader|editor|admin` and `tdarr admin`
  (enforced at the edge, see caddy.md). A new user gets nothing.
- **Deny:** clients jellyfin, grafana, immich, vikunja, actualbudget, gitlab
  and rustfin each override their browser flow with `<client> access`, which
  runs `Deny access` unless the user has the lowest role. Read vs write in
  Immich, Vikunja, Actual and GitLab is per album/project/budget in the app.
- **Revoke:** a group change applies at the next login only. Also *Sign out*
  the user's sessions here, then block or remove them in the app (Jellyfin:
  their devices too).

Landmine: **never empty `parent_group`.** Top-level groups use a single space.
`''` makes `/token` throw an NPE, which breaks every SSO login and the admin
console. Fix in the database:
`UPDATE keycloak_group SET parent_group = ' ' WHERE btrim(parent_group) = '';`
