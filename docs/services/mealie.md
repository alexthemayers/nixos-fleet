# Mealie (`mealie.alexmayers.co.za`)

Recipes and meal plans, in the [proxmox container](proxmox-container.md):
nixpkgs' module, `:9925`. No metrics of its own: the blackbox probe and the
systemd exporter cover it.

- **Data:** DB `mealie` (socket, peer auth as the DynamicUser `mealie`);
  recipe images and backups in `/var/lib/private/mealie` (state-backup).
- **Sign-in:** the edge's oauth2-proxy (group `mealie user`) is the login:
  Mealie trusts `X-Auth-Request-Preferred-Username` (= its username) and
  listens on loopback only. compress-proxy drops that header unless it came
  from xcloud-caddy. A person without a Mealie account clicks *Login with
  Keycloak* once: client `mealie` (redirect `/login*`, group mapper `groups`,
  flow `mealie access`) makes it, admin if in `mealie admin`.
- **Secrets:** `mealie/client_secret`.

Gotchas:
- Mealie wants `email_verified` true on the Keycloak user.
- While `changeme@example.com` exists, every admin login opens the setup
  wizard. The first start makes it: delete it.
- *Logout* lands on `/login?direct=1`, which skips the header sign-in; open `/`.
