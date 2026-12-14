# PostgreSQL (proxmox container)

`services/postgres.nix`. PostgreSQL 17, one cluster for every app. Moved here
from the cloud VM `xcloud-postgres` on 2026-12-11: the apps were 21 ms away
from it, and GitLab makes ~60 queries a request.

- **Data:** host dataset `ssd/postgres` (recordsize 16K), bound in at
  `/var/lib/postgresql`. ZFS never tears a page, so `full_page_writes` is off.
- **Access:** Unix socket with peer auth (no passwords) for GitLab, Grafana,
  Immich, Vaultwarden, Vikunja, rustfin, wger and Mealie. Keycloak's JDBC driver has no
  socket support: it uses `127.0.0.1:5432` with `postgres/keycloak_password`,
  which `postgresql-setup` writes to the role on every start. wger's PowerSync
  does the same with `postgres/wger_password` (role `wger` has `REPLICATION`).
- **WAL:** `wal_level = logical` for PowerSync's slot ([wger.md](wger.md)). No PgBouncer.
- **Databases:** `ensureDatabases` here; Immich's (and its `vector`/`vchord`
  extensions, reindexed on a vchord bump) come from `services.immich.database`,
  Vaultwarden's from `configurePostgres`.
- **Backups:** `postgresqlBackup` at 02:00, zstd, straight to
  `/mnt/nfs/backup-relay/postgres_backups` (`ssd/backup-relay`, 30 days, plus
  sanoid's snapshots). Same box as the data: there is no offsite copy.
  Restore: [restore-postgres.md](../runbooks/restore-postgres.md).
- **Monitoring:** exporter `proxmox:9187`; Grafana `Data/postgres`.

Gotchas:
- **Collation drift** after a glibc bump (`PostgresCollationVersionMismatch`):
  in each database, run `REINDEX INDEX CONCURRENTLY` on every index whose
  `indcollation` includes 100 (`indrelid >= 16384`), check
  `select count(*) from pg_index where not indisvalid` is 0, then
  `ALTER DATABASE "<db>" REFRESH COLLATION VERSION`.
- The cluster carries roles from the cloud era (passwords, `pgbouncer_exporter`).
  They are unused and harmless.
