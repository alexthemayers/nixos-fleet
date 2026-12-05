# Updates

Guests patch nightly (03:30, reboots 04:00–05:00); the rest is manual, after
the 02:00/03:00 backups. Check first: `make updates-status`, `fleet-updates`.

> - Never `qm reboot` a guest (it hangs); use `systemctl reboot` inside it.
> - Never `--tags packages` on the host playbook: it runs a full dist-upgrade.
> - Never `apt upgrade` `gitlab-ce`; it is held. Use `make updates-gitlab`.
> - Don't reboot the host unless every DKMS module built for the new kernel
>   (`CMD=dkms-gate`).

| What | When | How |
|---|---|---|
| One guest (109, 110, 112, then 111) | monthly | `make updates-guest HOST=<guest>`: ZFS snapshot, upgrade, reboot, verify |
| GitLab, one required stop | when due | set the version in `proxmox-gitlab-debian.yml`, then `BACKUPS_CONFIRMED=yes make updates-gitlab VERSION=<v>` (after `gitlab-backup create` and a ZFS snapshot of `ssd/gitlab`, `ssd/container-registry`) |
| Container images | monthly | bump digest + tag comment in the role defaults, `make deploy-debian-guest ANSIBLE_ARGS="--tags <app>"`, then `systemctl restart <unit>` and `podman image prune -a` as the app user |
| NixOS hosts | monthly | `nix flake update` on a branch, deploy `xcloud-postgres` and `xcloud-caddy` one at a time, then restart `prometheus-smokeping-exporter` |
| Proxmox host + TrueNAS | quarterly, ~12 min outage | `make updates-proxmox CMD=` `check`, `snapshot`, `upgrade`, `dkms-gate`, `shutdown-guests`, (TrueNAS UI update), `shutdown-truenas`, `reboot`, `start-guests`, `verify`. Outage steps need `CONFIRM=yes` |
| Snapshots | weekly | `make updates-snapshots CMD=prune` |

Gotchas:
- Caddy `hash mismatch ... caddy-src-with-plugins`: put the `got:` hash in `config/caddy-package.nix`.
- After `xcloud-postgres` moves glibc, check `PostgresCollationVersionMismatch`
  and reindex ([postgres.md](../services/postgres.md)) before any GitLab stop.
- Podman `cannot re-exec ... user namespace`: delete
  `/run/user/<uid>/libpod/tmp/pause.pid` if `pgrep -u <user>` is empty.
- Rotated vendor APT key: verify the fingerprint upstream, then update the
  sha256 in `inventory/group_vars/all.yml` or `ansible/roles/apt_repos`.
- Restore a guest root: stop the VM, `zfs clone` its `pre-update-*` snapshot
  via `qm guest exec 100`, copy the raw file back, destroy the clone.
