# Keycloak (`identity.alexmayers.co.za`)

Runs on `proxmox-applications-debian:7777` (health `:9000`), one instance, no
clustering. Database `keycloak` on `xcloud-postgres`. Realm `master` is the
live realm for every app's OIDC (Jellyfin, Grafana, GitLab, Vikunja, Actual,
Paperless, rustfin, oauth2-proxy, Proxmox).

- **Admin console:** the edge refuses `/admin*` unless the source is
  `100.64.0.0/10`. From the laptop, pin `identity.alexmayers.co.za` to
  `tailscale ip -4 xcloud-caddy` in `/etc/hosts` (browser DoH off; `dig`
  ignores `/etc/hosts`), or use `ssh -D 1080` through a fleet node.
- **Login:** user `admin`; the sops bootstrap password only seeds a new realm,
  it does not rotate an existing user.
- **Roles:** app access is client roles (`jellyfin:read`, `grafana:read`) under
  `default-roles-master`; admin is group membership (`jellyfin admin`,
  `grafana admin`). oauth2-proxy gets groups on the `groups` claim.

Landmine: **never empty `parent_group`.** Top-level groups use a single space.
`''` makes `/token` throw an NPE, which breaks every SSO login and the admin
console. Fix in the database:
`UPDATE keycloak_group SET parent_group = ' ' WHERE btrim(parent_group) = '';`
