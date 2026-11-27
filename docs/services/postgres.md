# PostgreSQL and PgBouncer Database Service Configuration

This document describes the deployment and configuration details of the **PostgreSQL** and **PgBouncer** services in the
`nixos-fleet` infrastructure.

## Overview

The database system provides structured relational storage for all services in the fleet. It is deployed on the
dedicated database node, **`xcloud-postgres`**.

## Networking and Ports

- **PostgreSQL Daemon (Internal)**: Listens on port **`5433`** (access restricted to localhost, local systemd peer user,
  or encrypted connections from the Tailscale subnet).
- **PgBouncer (External API)**: Listens on the standard port **`5432`** (accepts connections from the Tailscale network
  `100.64.0.0/10`).
- **Exporter**: Exposes prometheus metrics on `9187` (Postgres Exporter) and pgbouncer metrics.
  Postgres exporter 0.20 enables `--collector.postmaster` and
  `--collector.stat_checkpointer` (`services/postgres.nix` `extraFlags`) so
  boards can use `pg_postmaster_start_time_seconds` and
  `pg_stat_checkpointer_*` (PG17 moved checkpoint stats off bgwriter).
  `MemoryMax` stays 48M ([memory.md](../memory.md)).

## Secrets Management

Passwords for all database system roles are decrypted using SOPS under ownership `postgres` (mode `0400`):

- Role Passwords: `postgres/gitlab_password`, `vaultwarden_password`, `immich_password`, `grafana_password`,
  `keycloak_password`, `vikunja_password`, `paperless_password`,
  `rustfin_password`, and exporter passwords.
- `ssh_backup/privkey`: Private key used to sync SQL archives to `backup-relay@proxmox-dev`.

## Memory (1 GiB hub)

`xcloud-postgres` is sized for 1 GiB RAM / 1 CPU
([ADR](../adr/2026-09-04-xcloud-postgres-1g.md)). Module:
[services/postgres.nix](../../services/postgres.nix).

PostgreSQL: `shared_buffers=128MB`, `work_mem=4MB`, `max_connections=70`,
JIT off. PgBouncer bounds backends. Vector on this host is `MemoryMax=128M`
([ADR](../adr/2026-09-08-vector-replaces-alloy.md);
[memory.md](../memory.md)).

After switch, restart `postgresql.service` if it did not already (these
settings need a restart, not a reload). Confirm with `free -h` and:

```bash
sudo -u pgbouncer psql -h /run/pgbouncer -p 5432 -d pgbouncer -c 'SHOW POOLS;'
```

## PgBouncer Connection Pooling

PgBouncer is deployed in front of PostgreSQL to prevent connection
starvation and optimize memory overhead:

- **Default Mode**: Transaction pooling (`pool_mode = "transaction"`).
- **Exceptions**: Session pooling for Immich (`pool_size=16`),
  Vikunja (3), and Rustfin (10). Those clients use session-scoped
  features (advisory locks or prepared statements). `pool_size` must be
  set explicitly: it otherwise inherits `default_pool_size=4`, and Immich
  queued then `query_wait_timeout`. Immich at 8 still timed out during
  upload bursts (API + microservices). Rustfin's sqlx 0.8 pool defaults
  to 10 connections; session `pool_size` matches that.
- **Vikunja's own pool must not exceed its `pool_size`.** In session mode each
  Vikunja database connection holds a backend for its whole life. Vikunja
  defaults to 100 open connections; the per-minute cron jobs then queued a 4th
  client at PgBouncer, which dropped it at `query_wait_timeout` (120 s), and
  Vikunja exited and restarted every 3 minutes (2026-11-08). The apps role sets
  `database.maxopenconnections` and `maxidleconnections` to 3, equal to
  `pool_size`; `scripts/test_vikunja_pool.py` fails CI if they drift apart.
  `PgBouncerWaitingClients` and `ServiceCrashLooping` caught it.
- **Ignored startup parameters**: `ignore_startup_parameters` lists
  `extra_float_digits`, `search_path` and `default_transaction_isolation`.
  PgBouncer rejects any other startup parameter and the client exits at once
  (`FATAL: unsupported startup parameter`). Vikunja's pgx sends
  `search_path` (2.5+) and `default_transaction_isolation` (2.8+); the second
  crash-looped Vikunja 2.8.0 on 2026-11-08. The server default is read
  committed, so ignoring the parameter changes nothing a session gets.
  `config/eval-guards.nix` fails evaluation if one is dropped. A new client
  that crash-loops with that message needs its parameter added here.
- **Idle servers**: `server_idle_timeout=60` so auth_query and unused
  transaction-mode backends do not sit for days. That timeout does not
  drop a server assigned to a session client.
- **Idle-in-transaction**: `idle_transaction_timeout=0`. A 120s timer
  closed Immich's advisory-lock sessions (`CONNECTION_CLOSED` every ~2
  minutes) and crash-looped `immich-server`. Grafana's idle-in-transaction
  pin is already capped by `pool_size=5`.
- **Dynamic Authentication**: `auth_type = "scram-sha-256"` and
  `auth_query = "SELECT usename, passwd FROM pg_shadow WHERE usename=$1"`.
  PgBouncer queries PostgreSQL for passwords instead of a static file.
  The `postgres` database pool is 2 (auth_query + exporter).
  Named databases set `max_db_connections` to the same number as
  `pool_size` so the exporter does not report `max_connections=0`.

## Custom Setup & Immich Vector Extensions

PostgreSQL runs version **17** with vector extensions `pgvector` and `vectorchord` preloaded:

- **Bootstrap Service**: A oneshot systemd service (`postgresql-custom-setup`) runs after
  `postgresql-setup` (so `ensureUsers` / `ensureDatabases` have created new roles):
    - It waits for the immich database and for each role that gets a password.
    - Generates extensions for the `immich` database: `unaccent`, `uuid-ossp`, `cube`, `earthdistance`, `pg_trgm`,
      `vector`, and `vchord`.
    - Dynamically reads the sops-decrypted password files from `/run/secrets/` and runs SQL queries to set the passwords
      for each system role (`ALTER ROLE <name> WITH PASSWORD '<secret>';`). This keeps passwords out of the Nix store.

## Storage and Backups

- **Storage Layout**: Disk partitions are managed via Disko. The operating system runs on `/dev/vda` (20GB), while
  PostgreSQL's state `/var/lib/postgresql` is mapped to a dedicated block storage disk `/dev/vdb` (10GB) formatted as
  `ext4`.
- **JSON Log format**: PostgreSQL outputs logs in `jsonlog` format, stored at `/var/lib/postgresql/17/log/`. This allows
  Loki's Vector collector to scrape and parse database logs easily.
- **Backups**:
    - The backup system runs daily at 02:00, creating full SQL dumps compressed via `zstd` at `/var/backup/postgresql/`.
    - **Sync**: After backups complete, the service runs `rsync` over SSH to copy the archives to
      `backup-relay@proxmox-dev:/var/backup-relay/postgres_backups/` using the decrypted private key.
    - **Verify then delete**: A second `rsync --checksum --dry-run` pass writes its itemised diff to
      `$RUNTIME_DIRECTORY/verify.txt`. Any output there fails the unit and the local archives are kept; only a clean
      pass reaches the `find -delete` that frees `/var/backup/postgresql`. `postStart` runs as `postgres`, so the
      scratch file must live under the unit's `RuntimeDirectory` — a plain `/run/...` path is not writable and fails
      the unit every night while leaving the archives to pile up.
    - **Persistent timer**: `postgresqlBackup.timer` sets `Persistent=true` (`services/postgres.nix`, guarded in
      `config/eval-guards.nix`). The `BackupTimerStale` alert reads `systemd_timer_last_trigger_seconds`, which is 0
      for a timer with no stamp. Without `Persistent`, a reboot cleared the stamp and the alert fired on a healthy
      backup (2026-11-08). A dump missed while the host was down now runs at boot.

## Alerting

Postgres and PgBouncer rules live in `postgres` and `pgbouncer` groups in
[`roles/observability/files/rules.yaml`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml). The pool is
the real connection cliff; `PostgresTooManyConnections` watches the
backend. Dashboards: Postgres Exporter, PgBouncer.

| Alert | Catches |
|---|---|
| `PostgresTooManyConnections` | `pg_stat_activity` above 85% of max |
| `PostgresDeadlocksDetected` | deadlocks in 5m |
| `PostgresLowCacheHitRatio` | cache hit below 90% |
| `PgBouncerWaitingClients` | clients waiting on a pool for 1m |
| `PgBouncerPoolNearCapacity` | current / pool_size above 85% **and** waiting clients |
| `PgBouncerClientsNearMax` | client slots above 85% of 200 |
| `PostgresCollationVersionMismatch` | a database's recorded collation version differs from glibc's (critical, 10m) |
| `PostgresCollationCheckStale` | the collation timer has not written for 30m, or the series is gone |

PgBouncer dashboard reserve-pool panel uses gauge
`pgbouncer_databases_reserve_pool` (not `*_size`, and not `rate()`).

The collation alerts read `pg_database_collation_mismatch` and
`pg_collation_check_timestamp_seconds`, written every 5 minutes by
`postgres-collation-metric.timer` ([script](../../scripts/postgres-collation-metric.sh),
node_exporter textfile directory, no `postgres_exporter` query). Panels
**Postgres collation mismatch** and **Collation check age** are on the
`fleet-updates` dashboard.
([2026-11-08-postgres-collation-drift](../adr/2026-11-08-postgres-collation-drift.md))

## Collation after a glibc bump

A `flake.lock` bump can move glibc. Postgres records the collation version
each database was built under; when glibc differs, the journal warns
`database "…" has a collation version mismatch` and text btree indexes may
be mis-ordered until rebuilt. First seen 2026-11-08 (glibc 2.42 to 2.44, all
nine databases).

Check (the socket is on port 5433, not the default):

```bash
sudo -u postgres psql -p 5433 -Atc "select datname, datcollversion,
  pg_database_collation_actual_version(oid) from pg_database order by 1"
```

Repair, one database at a time, smallest first. It is online
(`REINDEX ... CONCURRENTLY`), so the apps keep running. It rebuilds only
indexes whose collation is the default (oid 100); vector and other
non-collation indexes are untouched. User indexes only: no catalog index
uses the default collation here (checked per database with
`indrelid < 16384`).

```sql
-- in each database; \gexec runs each generated statement on its own
select format('REINDEX INDEX CONCURRENTLY %s', i.indexrelid::regclass)
from pg_index i
where exists (select 1 from unnest(i.indcollation) x where x = 100)
  and i.indrelid >= 16384
order by pg_relation_size(i.indexrelid)
\gexec

select count(*) from pg_index where not indisvalid;  -- must be 0
ALTER DATABASE "<name>" REFRESH COLLATION VERSION;
```

Stop on the first error and fix invalid `_ccnew` leftovers before going on.
A unique index that fails to rebuild holds duplicates: that is the data the
alert exists to catch. Before starting, check free space on
`/var/lib/postgresql` (the largest index is 34 MB, in `immich`) and that
last night's `postgresqlBackup` landed. 2026-11-08: 1,770 indexes in about
40 s.

## After 17.12

A dump/restore is not required
([17.12 release notes](https://www.postgresql.org/docs/release/17.12/)),
but two kinds of existing index are not repaired by the package update and
must be rebuilt: btree indexes on `bpchar` (no length; `CHAR(n)` is safe)
and GiST indexes using `gist_trgm_ops` (`contrib/pg_trgm`; GitLab uses
these heavily).

Run this after the 17.12 binary is in use (after `make deploy-host
HOST=xcloud-postgres` and the reboot). In each database, on port 5433,
the same way as the collation repair. If the first query prints nothing
in every database, there is nothing to rebuild.

```sql
-- in each database; \gexec runs each generated statement on its own
select distinct format('REINDEX INDEX CONCURRENTLY %s', i.indexrelid::regclass)
from pg_index i
join pg_class c on c.oid = i.indexrelid
join pg_am am on am.oid = c.relam
join pg_opclass oc on oc.oid = any(i.indclass::oid[])
where i.indrelid >= 16384
  and ((am.amname = 'btree' and oc.opcintype = 'bpchar'::regtype)
       or oc.opcname = 'gist_trgm_ops')
\gexec
select count(*) from pg_index where not indisvalid;  -- must be 0
```

Stop on the first error and fix invalid `_ccnew` leftovers before going on.
