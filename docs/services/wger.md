# wger (`fitness.alexmayers.co.za`)

Workouts, nutrition and body measurements, in the [proxmox
container](proxmox-container.md): upstream's image (`podman-wger`, gunicorn
`:8099`) and PowerSync (`podman-wger-powersync`, `:8100`, metrics `:9260`),
the app's offline sync; rootless Podman as `wger` (uid 2002). The iOS app
imports Apple Health (weight, heart rate, sleep, steps, ...) as measurements.

- **Data:** DB `wger` (Django over the socket; PowerSync over TCP with
  `postgres/wger_password`, its state in schema `powersync`). Uploads in
  `/var/lib/wger/media`; `static/` is rebuilt at each start. compress-proxy
  serves both and sends `/ps/` to PowerSync.
- **Sign-in:** oauth2-proxy (group `wger user`) guards the edge, except the
  app's Bearer `/api/*` and `/ps/*`, version checks, token refresh, `/media`,
  `/static` (a browser page visit still logs in); `/user/login` jumps to wger's Keycloak
  client `wger` (`SocialApp` in the DB). Registration is closed, so a first SSO login fails: link each
  person by hand, a `User` plus a `SocialAccount` (`provider` `keycloak`,
  `uid` = Keycloak user id). The phone app signs in through the browser. The
  empty-DB bootstrap made `admin`/`adminadmin`: disabled.
- **Secrets:** `wger/env`: `SECRET_KEY`, `JWT_*` (`./manage.py generate-jwt-keys`).
- **Ingredients:** loaded once (`sync-ingredients-bulk --set-mode insert`, ~1
  GB); refresh with `update`. Exercises sync at each start. No Celery/Redis.
- **Shell:** `systemd-run -M proxmox --uid=wger -E XDG_RUNTIME_DIR=/run/user/2002 --pty bash`, then `podman exec -it wger bash`.

Gotchas:
- Update wger and PowerSync's sync rules (`syncRules` in
  `services/wger.nix`) together: stale rules fail silently in the app.
- PowerSync's replication slot holds WAL while it is down
  (`PostgresReplicationSlotInactive`); past 10 GB Postgres invalidates it and
  PowerSync must resync. Removing wger: `pg_drop_replication_slot` first.
