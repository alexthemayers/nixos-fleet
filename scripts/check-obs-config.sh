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
  rm -rf "${prom_tmp:-}"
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
if [ -f "$PROM" ]; then
  resolve_promtool() {
    if command -v promtool >/dev/null 2>&1; then
      command -v promtool
      return 0
    fi
    # shellcheck source=scripts/nix-common.sh
    source "$ROOT/scripts/nix-common.sh"
    local out
    out=$(nix_build_with_builder 'nixpkgs#prometheus.cli') || return 1
    printf '%s' "$out/bin/promtool"
  }
  echo "Checking prometheus.yml syntax..."
  promtool=$(resolve_promtool)
  # rule_files points at the guest path; --syntax-only skips missing files.
  if "$promtool" check config --help 2>&1 | grep -q syntax-only; then
    "$promtool" check config --syntax-only "$PROM"
  else
    # Older promtool: copy with local rule_files for a full check.
    prom_tmp=$(mktemp -d)
    cp "$PROM" "$prom_tmp/prometheus.yml"
    cp "$ROOT/collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml" \
      "$prom_tmp/rules.yaml"
    # Rewrite rule_files to the temp dir.
    sed -i.bak 's|/etc/prometheus/rules.yaml|'"$prom_tmp"'/rules.yaml|' "$prom_tmp/prometheus.yml"
    "$promtool" check config "$prom_tmp/prometheus.yml"
  fi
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
