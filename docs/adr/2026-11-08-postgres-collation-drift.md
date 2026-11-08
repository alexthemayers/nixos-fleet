---
status: accepted
date: 2026-11-08
---

# Postgres collation drift after a glibc bump is alerted and fixed by targeted reindex

## Context and Problem Statement

`xcloud-postgres` runs every application database under `en_US.UTF-8` from
glibc. The 2026-11-08 `flake.lock` bump moved glibc from 2.42 to 2.44.
Postgres records the collation version a database was built under, and after
the deploy all nine databases warned `collation version mismatch`. Nothing
alerted: text btree indexes may be mis-ordered and unique indexes can accept
duplicates until they are rebuilt, with no symptom. How is that drift made
visible and repaired after a nixpkgs bump?

## Decision Drivers

* The warning appears only in the Postgres journal and on a new connection.
* `xcloud-postgres` is a 1 GiB single point of failure
  ([2026-09-04-xcloud-postgres-1g](2026-09-04-xcloud-postgres-1g.md)); a repair
  must not block the apps or need much RAM.
* `postgres_exporter` 0.20 has no collation series, and its `--extend.query-path`
  is deprecated.
* The node_exporter textfile directory is already how this fleet exports
  series nothing else provides
  ([2026-09-07-hardware-and-vfio-monitoring](2026-09-07-hardware-and-vfio-monitoring.md)).

## Considered Options

* Ignore the warning
* `postgres_exporter` custom queries file
* Textfile metric from a timer, alert on it, repair with targeted
  `REINDEX INDEX CONCURRENTLY` per database
* Blanket `REINDEX DATABASE CONCURRENTLY`

## Decision Outcome

Chosen option: "Textfile metric from a timer, alert on it, repair with
targeted `REINDEX INDEX CONCURRENTLY` per database", because it detects the
drift on a series nothing else provides without relying on a deprecated
exporter flag, and the repair rebuilds exactly the indexes the library
change can affect.

* `postgres-collation-metric.timer` (every 5 minutes) runs
  `scripts/postgres-collation-metric.sh` and writes
  `pg_database_collation_mismatch{datname}` and
  `pg_collation_check_timestamp_seconds`.
* `PostgresCollationVersionMismatch` (critical) and
  `PostgresCollationCheckStale` (warning) live in the `postgres` rule group;
  panels are on `fleet-updates`.
* Repair is in
  [postgres.md](../services/postgres.md#collation-after-a-glibc-bump): rebuild
  every index whose `indcollation` includes the default collation (oid 100),
  then `ALTER DATABASE ... REFRESH COLLATION VERSION`. Non-collation indexes
  (vector, for example) are left alone.

### Consequences

* Good, because the next glibc bump pages instead of waiting for corrupt reads
* Good, because the repair is online and cost about 40 s for 1,770 indexes
  (140 MB) on 2026-11-08
* Bad, because the collector reads one more file path and unit on a hub
* Neutral, because the collation provider is unchanged (libc); moving to ICU
  or the builtin provider would remove the drift but is a separate decision

## Validation

* `make test-postgres-collation-metric` runs in `make ci`: a mismatch is `1`,
  and a failing or empty query publishes nothing.
* `make check-alert-rules` passes for both alerts.
* After the deploy, `pg_database_collation_mismatch` has one series per
  database on `host="xcloud-postgres"`, all `0`.

## Pros and Cons of the Options

### Ignore the warning

* Bad, because mis-ordered indexes are silent data risk

### `postgres_exporter` custom queries

* Good, because no new unit
* Bad, because `--extend.query-path` is marked deprecated in 0.20

### Textfile metric and targeted reindex (chosen)

* Good, because tested, alertable, and online
* Bad, because one more timer to keep alive (hence the stale alert)

### Blanket `REINDEX DATABASE CONCURRENTLY`

* Good, because simpler to state
* Bad, because it also rebuilds indexes the change cannot affect (Immich
  vector indexes) on a 1 GiB host
