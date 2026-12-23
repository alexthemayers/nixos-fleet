# Restore PostgreSQL (proxmox container)

Not drill-tested. Expect about half an hour of downtime.

> - This does not restore app files (Immich photos etc.) or GitLab;
>   for GitLab, pick one source for its database: this dump or
>   [restore-gitlab.md](restore-gitlab.md), not both.
> - A bad last hour is quicker to undo from a snapshot:
>   `/mnt/ssd/postgres/.zfs/snapshot/` (daily) with Postgres stopped.

Dumps: daily at 02:00, `all_<timestamp>.sql.zstd` in
`/mnt/nfs/backup-relay/postgres_backups/` in the container
(`/mnt/ssd/backup-relay/postgres_backups/` on the host), 30 days.

1. In the container, stop the writers: `keycloak`, `gitlab.target`,
   `grafana`, `immich-server`, `vikunja`, `vaultwarden`, `rustfin`, `mealie`,
   `sonarr`, `radarr`, `lidarr`, `prowlarr`, `bazarr`, `ntfy-sh`, `invidious`, `pinchflat`,
   `podman-wger-powersync`, `podman-wger`, `podman-invoices`.
2. Stop `postgresql`. Move `/var/lib/postgresql/19` aside.
3. `systemctl start postgresql` alone: it comes up empty and makes the app
   roles and databases.
4. `zstd -d -c all_<timestamp>.sql.zstd | sudo -u postgres psql -d postgres`
   (errors that a role or database already exists are expected).
5. `systemctl restart postgresql-setup` (Keycloak's and wger's passwords,
   Immich's extensions), then start the apps. Check one login per app.
   PowerSync's slot is not in the dump: it makes a new one and resyncs.
