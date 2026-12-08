#!/bin/bash
# Count the repositories `apt-get update` cannot refresh, for the textfile
# collector (AptRepositoryFailing). apt-daily.service succeeds and the apt
# cache stays fresh while one repository fails: Vector's rotated signing key
# went unnoticed from 2026-12-04 until a deploy failed on 2026-12-08.
# Runs after apt-daily (ExecStartPost); apt prints one "Err:" per failed source.
set -uo pipefail

out=/var/lib/prometheus/node-exporter/apt-update.prom
errors=$(apt-get -q update 2>&1 | grep -c '^Err:')

{
  echo "# HELP apt_update_errors Repositories apt-get update could not refresh"
  echo "# TYPE apt_update_errors gauge"
  echo "apt_update_errors ${errors:-0}"
} > "$out.tmp"
mv "$out.tmp" "$out"
