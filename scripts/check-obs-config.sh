#!/usr/bin/env bash
# PromQL + Alertmanager (+ Prometheus syntax) gates for committed YAML.
# Wired into GitLab CI. Prefer .#ci-tools on PATH (promtool, amtool, PyYAML).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

"$ROOT/scripts/check-prometheus-rules.sh"
"$ROOT/scripts/check-alertmanager-config.sh"

hosts_json=$(mktemp)
cleanup_obs() {
  rm -f "$hosts_json"
}
trap cleanup_obs EXIT
# Prefer nix eval of fleet.inventory.hosts; HOSTS_JSON overrides (tests).
if [ -n "${HOSTS_JSON:-}" ]; then
  cp "$HOSTS_JSON" "$hosts_json"
else
  nix eval --json \
    '.#nixosConfigurations.xcloud-caddy.config.fleet.inventory.hosts' \
    >"$hosts_json"
fi
python3 "$ROOT/scripts/check-dashboard-jobs.py" "$hosts_json"

PROM="$ROOT/collections/ansible_collections/fleet/debian_guest/roles/observability/files/prometheus.yml"
[ -f "$PROM" ] || { echo "missing $PROM" >&2; exit 1; }
if [ -f "$PROM" ]; then
  # shellcheck source=scripts/nix-common.sh
  source "$ROOT/scripts/nix-common.sh"
  echo "Checking prometheus.yml syntax..."
  if ! promtool=$(resolve_promtool) || [ ! -x "$promtool" ]; then
    echo "promtool not on PATH and nix build failed. In CI, realize .#ci-tools." >&2
    exit 1
  fi
  # rule_files points at the guest path, so skip the missing-file check.
  "$promtool" check config --syntax-only "$PROM"
  echo "✓ prometheus.yml ok"

  # Alerts that must fire on a synthetic incident and stay quiet when healthy.
  # nullglob is not set: an empty directory must fail, not pass vacuously.
  echo "Running promtool rule tests..."
  tests=("$ROOT"/scripts/rule-tests/*.test.yaml)
  [ -e "${tests[0]}" ] || { echo "no rule tests in scripts/rule-tests" >&2; exit 1; }
  "$promtool" test rules "${tests[@]}"
  echo "✓ rule tests ok"
fi

echo "✓ Observability config checks passed"
