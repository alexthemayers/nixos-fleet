#!/usr/bin/env bash
# Write node_exporter textfile metrics for Postgres collation drift.
#
# A glibc bump (nixpkgs update) changes the collation version the OS provides.
# Postgres records the version each database was built under; when the two
# differ, text btree indexes may be ordered wrongly until they are rebuilt
# (docs/services/postgres.md, "Collation after a glibc bump").
#
#   pg_database_collation_mismatch{datname}  1 when recorded != provided
#   pg_collation_check_timestamp_seconds     when this ran (staleness alert)
#
# Environment:
#   PSQL      psql command (default: psql). Must reach the server on its own.
#   PROM_DIR  textfile directory (default: /var/lib/prometheus-node-exporter)
set -euo pipefail

PSQL="${PSQL:-psql}"
PROM_DIR="${PROM_DIR:-/var/lib/prometheus-node-exporter}"
OUT="$PROM_DIR/pg_collation.prom"

# template0 does not allow connections and records no version: skip it.
QUERY="select datname, (datcollversion is distinct from pg_database_collation_actual_version(oid))::int from pg_database where datallowconn order by 1"

tmp=$(mktemp "$PROM_DIR/.pg_collation.XXXXXX")
trap 'rm -f "$tmp"' EXIT

# Capture first: a failing psql must fail the unit and leave the old file
# (and its aging timestamp) in place, not publish an empty "all clear".
rows=$($PSQL -X -At -F '|' -d postgres -c "$QUERY")
if [ -z "$rows" ]; then
  echo "postgres-collation-metric: query returned no databases" >&2
  exit 1
fi

{
  echo '# HELP pg_database_collation_mismatch 1 when the collation version recorded in the database differs from the one the OS provides (rebuild text indexes, then REFRESH COLLATION VERSION).'
  echo '# TYPE pg_database_collation_mismatch gauge'
  while IFS='|' read -r datname mismatch; do
    echo "pg_database_collation_mismatch{datname=\"$datname\"} $mismatch"
  done <<<"$rows"
  echo '# HELP pg_collation_check_timestamp_seconds Unix time of the last collation check.'
  echo '# TYPE pg_collation_check_timestamp_seconds gauge'
  echo "pg_collation_check_timestamp_seconds $(date +%s)"
} >"$tmp"

chmod 0644 "$tmp"
mv "$tmp" "$OUT"
trap - EXIT
