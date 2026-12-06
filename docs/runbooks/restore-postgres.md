# Restore PostgreSQL (`xcloud-postgres`)

Not drill-tested. Expect about an hour of downtime.

> - Restore through Postgres on **5433**. Port 5432 is PgBouncer and cannot
>   run a restore.
> - This does not restore app files (Immich photos etc.) or GitLab;
>   for GitLab, pick one source for its database: this dump or
>   [restore-gitlab.md](restore-gitlab.md), not both.

Dumps: daily at 02:00, zstd, rsynced to `backup-relay@proxmox:2222`
(`/mnt/ssd/backup-relay/postgres_backups/` on the host, 30 days), then deleted
locally. Target is `backupTarget` in `services/postgres.nix`.

1. Stop the writers: Keycloak, GitLab, Grafana, Immich, Vikunja,
   Vaultwarden, rustfin.
2. Copy `all_<timestamp>.sql.zstd` onto `xcloud-postgres`.
3. Stop PgBouncer, then Postgres. Move `/var/lib/postgresql/17` aside.
4. Start Postgres only (it comes up empty).
5. `zstd -d -c all_<timestamp>.sql.zstd | psql -p 5433 -d postgres`
6. Run `systemctl start postgresql-custom-setup` so role passwords match sops.
7. Start PgBouncer, then the apps. Check one login per app.
