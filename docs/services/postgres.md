# PostgreSQL, PgBouncer, Redis (`xcloud-postgres`)

`services/postgres.nix`, `services/redis.nix`. 1 GiB RAM; data on `/dev/vdb`.

- **Ports:** PgBouncer `5432` (what apps use, tailnet only); Postgres `5433`
  (local and admin). Restores and `psql` admin go to 5433.
- **Pooling:** transaction mode by default. Session mode with explicit
  `pool_size` for Immich (16), rustfin (10) and Vikunja (3). Vikunja's own
  `maxopenconnections` must stay ≤ its pool, or it crash-loops at
  `query_wait_timeout`. GitLab's advisory-lock release can fail through
  transaction mode ([updates.md](../runbooks/updates.md)).
- **Auth:** PgBouncer `auth_query` on `pg_shadow` (scram). Role passwords are
  set from sops by `postgresql-custom-setup`, which also creates Immich's
  `vector`/`vchord` extensions.
- **Redis:** two instances, one per consumer, password + `allkeys-lru`:
  `6379` oauth2-proxy sessions, `6380` Vikunja.
- **Backups:** 02:00 `zstd` dumps, rsynced to `backup-relay@proxmox:2222`
  (`ssd/backup-relay/postgres_backups`, write-only `rrsync`), checksum-verified,
  then deleted locally. Restore: [restore-postgres.md](../runbooks/restore-postgres.md).

Gotchas:
- A client that dies with `unsupported startup parameter` needs that
  parameter in PgBouncer's `ignore_startup_parameters`.
- `idle_transaction_timeout` must stay 0: a timeout killed Immich's
  advisory-lock sessions.
- **Collation drift** after a glibc bump (`PostgresCollationVersionMismatch`):
  in each database, run `REINDEX INDEX CONCURRENTLY` on every index whose
  `indcollation` includes 100 (`indrelid >= 16384`), check
  `select count(*) from pg_index where not indisvalid` is 0, then
  `ALTER DATABASE "<db>" REFRESH COLLATION VERSION`.
