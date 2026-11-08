# Deployments

This document describes how the `nixos-fleet` configuration is verified and
deployed to target hosts.

## Deployment Architecture

Production activation builds on the native builder and `nix copy`s the
closure with `deploy-rs`, then `switch-to-configuration`. Hosts substitute
from `cache.nixos.org`. Attic is removed
([adr/2026-11-03-decommission-attic.md](adr/2026-11-03-decommission-attic.md)).

GitLab CI does not build or deploy. It only runs the lint gate. The
operator activates the three NixOS hosts (`xcloud-caddy`,
`xcloud-postgres`, `gaming`) from `proxmox-dev`
([adr/2026-11-05-ci-lint-only.md](adr/2026-11-05-ci-lint-only.md)).

```mermaid
graph TD
    GitLab[GitLab Repository] -->|Push| CI[GitLab CI]
    CI -->|test| Gate[lint fmt inventory ansible shellcheck obs secrets-keys]
    Op[Operator on proxmox-dev] -->|deploy-host.sh| Host[NixOS host]
```

## Operator commands

```bash
make lint
make fmt-check
make check-inventory
make ansible-lint                                # ansible/ + fleet.debian_guest
make changed-hosts                               # toplevels that differ from BEFORE (default origin/main)
make deploy-host HOST=xcloud-caddy               # build + nix copy + switch (on proxmox-dev)
make deploy-proxmox-host                         # Ansible: Proxmox VE hypervisor (not NixOS)
make deploy                                      # production fleet including gaming
make deploy-gaming                               # same path, gaming only
make bench-jellyfin-io                           # 4K Jellyfin I/O bench on proxmox-applications-debian
make jellyfin-library-audit                      # read-only NFO / path audit on that guest
make router-status                               # log in to the LAN router from proxmox-dev
make reboot-router                               # reboot it on request (`ROUTER_ARGS=--dry-run|--force`)
make updates-status                              # pending updates on the hypervisor and the four Debian guests
make updates-guest HOST=proxmox-dev              # monthly apt window for one guest (runbook order: 109, 110, 112, 111)
make updates-gitlab VERSION=19.2.10-ce.0         # one gitlab-ce stop; needs BACKUPS_CONFIRMED=yes
make updates-proxmox CMD=dkms-gate               # quarterly hypervisor steps; outage steps need CONFIRM=yes
make updates-snapshots CMD=list                  # pre-update-* snapshots; CMD=prune removes those older than 7 days
```

## deploy-rs Configuration

Targets are defined inside the `deploy.nodes` attribute in
[flake.nix](../flake.nix).

Nodes are constructed by a `mkNode` helper so these settings are declared
once rather than repeated per host:

- `hostname`: The MagicDNS Tailscale host name
- `sshUser`: `root`
- `sshOpts`: ControlMaster multiplexing plus `IdentitiesOnly` and the repo
  `ssh/fleet_known_hosts`
- `path`: The compiled system profile from `nixosConfigurations.<hostname>`
- `magicRollback`: `true` by default
- `remoteBuild`: `true` by default; hosts that set `remoteBuild = false`
  still compile on the builder when using `deploy-host.sh`

## CI/CD Pipeline

The GitLab CI configuration is defined in
[.gitlab-ci.yml](../.gitlab-ci.yml). GitHub
[`.github/workflows/lint.yml`](../.github/workflows/lint.yml) mirrors the
same gate. GitLab is CI of record
([adr/2026-11-05-ci-lint-only.md](adr/2026-11-05-ci-lint-only.md)).

### Test job

One job, always. `resource_group: proxmox-dev-nix` so it does not overlap
other Nix evals on the 12 GiB builder:

- [`scripts/lint.sh`](../scripts/lint.sh) (`nix flake check --all-systems --no-build`)
- `make fmt-check` (`nix fmt -- --ci`)
- [`scripts/check-inventory.sh`](../scripts/check-inventory.sh) (incl. Debian guest ⊆ inventory)
- [`scripts/ansible-lint.sh`](../scripts/ansible-lint.sh) (roles + playbook syntax-check)
- [`scripts/check-jellyfin-xml.sh`](../scripts/check-jellyfin-xml.sh)
- [`scripts/shellcheck.sh`](../scripts/shellcheck.sh)
- [`scripts/check-obs-config.sh`](../scripts/check-obs-config.sh) (promtool + amtool + [`check-dashboard-jobs.py`](../scripts/check-dashboard-jobs.py) via `.#ci-tools`; Graphite job labels, remote-write leftovers, mountstats ARGS)
- [`scripts/check-secrets-keys.py`](../scripts/check-secrets-keys.py) (required key names; no decrypt)
- `make test-router-reboot` (pure helpers; no live router)
- `make test-updates-scripts` (`updates-*.sh` against a fake `ssh`; refusal paths only)
- `make test-check-dashboard-jobs` (pure helpers for the dashboard job guard)
- `nix build .#packages.x86_64-linux.jellyfin-io-bench` on the GitLab builder
- `live-promql` job (`allow_failure`): scheduled/manual only; `make check-live-promql` audits every dashboard/rule metric name against live Prometheus on the tailnet ([2026-11-07-dashboard-promql-guards](adr/2026-11-07-dashboard-promql-guards.md)). Local Darwin needs PyYAML (`nix-shell -p python3Packages.pyyaml` or `.#ci-tools` on PATH).

No select stage, no child pipeline, no deploy jobs. `SSH_PRIVATE_KEY` is
not used by CI.

## Proxmox hypervisor (Ansible)

The VE host is not a flake target. Apply it with `make deploy-proxmox-host`
from [`ansible/`](../ansible/). See
[services/proxmox-host.md](services/proxmox-host.md) and
[adr/2026-08-31-proxmox-ansible.md](adr/2026-08-31-proxmox-ansible.md).
Lint it with `make ansible-lint` (also covers `fleet.debian_guest`).

## Operator machine

Edits land on the Darwin checkout. **Deploys run on
`root@proxmox-dev`.** The fleet is x86_64 only; `rpi4` is decommissioned
and there is no aarch64 host. Do not `make deploy` from the laptop store or
from `gaming`.

```bash
rsync -az --delete --exclude='.git/' --exclude='result' --exclude='.direnv/' \
  /Users/alex/code/nixos-fleet/ root@proxmox-dev:/root/nixos-fleet-deploy/
ssh -A root@proxmox-dev 'bash -s' << 'EOF'
set -euo pipefail
export PATH="/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:$PATH"
cd /root/nixos-fleet-deploy
./scripts/deploy-host.sh <host>
EOF
```

`proxmox-dev` has no root deploy key. `ssh -A` forwards the operator agent
so `nix copy` and `switch-to-configuration` can hop to the target. Plain
`ssh` fails with `Permission denied (publickey)`.

`--exclude='.git/'` means the copy is a path flake: every file on disk is
visible (including untracked). A `nix` eval **in this git checkout** only
sees tracked files — `git add` new Nix/Go/Python that a module references
or lint fails.

## Local vs GitLab

| | Local | GitLab |
|---|---|---|
| Nix | already installed on proxmox-dev | `nixos/nix` image + `.#ci-tools` |
| SSH | operator keys + `ssh/fleet_known_hosts` | not used (no deploy jobs) |
| Gate | `make ci` | `make ci` in `test` |
| Deploy | `deploy-host.sh` on proxmox-dev | none |

A green pipeline is not a license to deploy. GitHub Actions mirrors the
gate and has no tailnet.

## Scripts

| Script | Make target | Notes |
|---|---|---|
| [scripts/lint.sh](../scripts/lint.sh) | `make lint` | `flake check --all-systems --no-build` |
| [scripts/ansible-lint.sh](../scripts/ansible-lint.sh) | `make ansible-lint` | both Ansible trees; Galaxy deps; offline |
| [scripts/check-inventory.sh](../scripts/check-inventory.sh) | `make check-inventory` | Makefile ↔ Nix; calls debian-inventory |
| [scripts/check-debian-inventory.sh](../scripts/check-debian-inventory.sh) | (via `check-inventory`) | Debian guests ⊆ `fleet.inventory.hosts` |
| [scripts/check-jellyfin-xml.sh](../scripts/check-jellyfin-xml.sh) | `make check-jellyfin-xml` | well-formed XML under apps role; **in CI** |
| [scripts/shellcheck.sh](../scripts/shellcheck.sh) | `make shellcheck` | `scripts/*.sh`; **in CI** via `.#ci-tools` |
| [scripts/check-secrets.sh](../scripts/check-secrets.sh) | `make check-secrets` | age key decrypt; **not CI** |
| [scripts/check-secrets-keys.py](../scripts/check-secrets-keys.py) | `make check-secrets-keys` | required key names; **in CI**; no decrypt |
| [scripts/check-prometheus-rules.sh](../scripts/check-prometheus-rules.sh) | `make check-prometheus-rules` | hygiene + promtool on committed `rules.yaml` |
| [scripts/check-alert-rules.py](../scripts/check-alert-rules.py) | (via `check-prometheus-rules`, `make lint`) | unique alertname/severity, summary + description, severity `warning`/`critical` |
| [scripts/check-prometheus-scrapes.py](../scripts/check-prometheus-scrapes.py) | (via `make lint`) | scrape targets ⊆ `fleet.inventory.hosts`; `host` relabel |
| [scripts/check-vector-config.py](../scripts/check-vector-config.py) | `make check-vector-config` | renders every Vector config, fails on drift from `config/vector/`, `vector validate`; **in CI** ([vector.md](services/vector.md)) |
| [scripts/check-ansible-module-args.py](../scripts/check-ansible-module-args.py) | (via `make ansible-lint`) | every task argument exists on its module per `ansible-doc` (lint and `--check` do not catch `copy: delete:`); **in CI** |
| [scripts/check-ansible-downloads.py](../scripts/check-ansible-downloads.py) | `make check-ansible-downloads` | every `get_url` has a `checksum`, no `signed_by` URL, no `apt_key`, collections version-pinned; **in CI** |
| [scripts/check-docs-links.py](../scripts/check-docs-links.py) | `make check-docs-links` | relative links, `scripts/*` refs and `make <target>` refs outside ADRs; **in CI** |
| [scripts/test_makefile.py](../scripts/test_makefile.py) | `make test-makefile` | `ci` prerequisites exist, `.PHONY` complete, every checker and `test_*.py` reached by `make ci`; **in CI** |
| [scripts/check-alertmanager-config.sh](../scripts/check-alertmanager-config.sh) | (via `check-obs-config`) | `amtool check-config` on committed `alertmanager.yml` |
| [scripts/check-obs-config.sh](../scripts/check-obs-config.sh) | `make check-obs-config` | promtool + amtool (+ prom syntax); **in CI** via `.#ci-tools` |
| [scripts/changed-hosts.sh](../scripts/changed-hosts.sh) | `make changed-hosts` | toplevel outPath vs `BEFORE` (default `origin/main`); `--all` |
| [scripts/deploy-host.sh](../scripts/deploy-host.sh) | `make deploy-host HOST=` | deploy-rs from builder store; skip switch if toplevel matches |
| [scripts/nix-develop.sh](../scripts/nix-develop.sh) | | wrapper around `nix develop` |
| [scripts/update-known-hosts.sh](../scripts/update-known-hosts.sh) | `make update-known-hosts` | from a trusted workstation `known_hosts` |
| [scripts/run-router-reboot.sh](../scripts/run-router-reboot.sh) | `make router-status`, `make reboot-router` | [runbook](runbooks/router-reboot.md) |
| [scripts/jellyfin-library-audit.sh](../scripts/jellyfin-library-audit.sh) | `make jellyfin-library-audit` | read-only; SSH to proxmox-applications-debian |
| [scripts/updates-status.sh](../scripts/updates-status.sh) | `make updates-status` | read-only apart from `apt-get update`; fails on an unreachable host ([runbook](runbooks/updates.md)) |
| [scripts/updates-guest.sh](../scripts/updates-guest.sh) | `make updates-guest HOST=` | snapshot, `apt-get upgrade`, in-guest reboot, verify; refuses 110 without the `gitlab-ce` hold |
| [scripts/updates-gitlab.sh](../scripts/updates-gitlab.sh) | `make updates-gitlab VERSION=` | one required stop; unhold, `gitlab` role, one retry on the advisory-lock release failure, hold on any exit, readiness + migrations; needs `BACKUPS_CONFIRMED=yes` |
| [scripts/updates-proxmox.sh](../scripts/updates-proxmox.sh) | `make updates-proxmox CMD=` | `check`, `snapshot`, `upgrade`, `dkms-gate`, `shutdown-guests`, `shutdown-truenas`, `reboot`, `start-guests`, `verify`; outage steps need `CONFIRM=yes` |
| [scripts/updates-snapshots.sh](../scripts/updates-snapshots.sh) | `make updates-snapshots CMD=` | `list`, `prune` (only `pre-update-*` older than 7 days) |
| [scripts/updates-lib.sh](../scripts/updates-lib.sh) | (sourced) | host table, `rsh`, snapshot and verify helpers for the `updates-*` scripts |
| [scripts/test_updates_scripts.py](../scripts/test_updates_scripts.py) | `make test-updates-scripts` | fake `ssh`/`make`/`ansible-playbook` on `PATH`; refusal paths; **in CI** |
| [scripts/postgres-collation-metric.sh](../scripts/postgres-collation-metric.sh) | `postgres-collation-metric.timer` on `xcloud-postgres` | writes `pg_database_collation_mismatch` for the textfile collector ([postgres.md](services/postgres.md#collation-after-a-glibc-bump)) |
| [scripts/test_obs_tailscale_env.py](../scripts/test_obs_tailscale_env.py) | `make test-obs-tailscale-env` | the exporter env task strips quotes and the deploy check fails on a leftover one; **in CI** |
| [scripts/test_apps_image_pull.py](../scripts/test_apps_image_pull.py) | `make test-apps-image-pull` | the apps role pulls each pinned registry image as the app user, with `TMPDIR` on disk, before the unit starts (the unit's tmpfs `TMPDIR` counts against `MemoryHigh`); local builds are skipped; **in CI** |
| [scripts/test_unit_memory_throttle.py](../scripts/test_unit_memory_throttle.py) | `make test-unit-memory-throttle` | `unit-memory-throttle.sh` against a fake cgroup tree (wrong counter, uncapped units, atomic write) and the monitoring-role tasks that install it on every guest; **in CI** |
| [scripts/test_postgres_collation_metric.py](../scripts/test_postgres_collation_metric.py) | `make test-postgres-collation-metric` | fake `psql`; a failing or empty query publishes nothing; **in CI** |

`make edit-secrets HOST=` / `make updatekeys` for sops. Ansible
(`make deploy-proxmox-host`) is not Nix; see
[services/proxmox-host.md](services/proxmox-host.md).

## Rollback

Every activation leaves a NixOS generation on the host. To walk one back,
or to recover a host that stopped answering SSH, see
[runbooks/rollback.md](runbooks/rollback.md). `make reboot-all` iterates
`CLOUD_HOSTS` and is a reboot, not a rollback.
