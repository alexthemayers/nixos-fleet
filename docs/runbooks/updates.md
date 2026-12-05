# Updates

The GitLab guest patches nightly (03:30, reboot 04:00–05:00); the rest is
manual, after the 02:00/03:00 backups. Check first: `make updates-status`,
`fleet-updates`.

> - Never `qm reboot` a guest (it hangs); use `systemctl reboot` inside it.
> - Never `--tags packages` on the host playbook: it runs a full dist-upgrade.
> - Never `apt upgrade` `gitlab-ce`; it is held. Use `make updates-gitlab`.
> - Don't reboot the host unless every DKMS module built for the new kernel
>   (`CMD=dkms-gate`).

| What | When | How |
|---|---|---|
| GitLab guest (VM 110) | monthly | `make updates-guest HOST=proxmox-gitlab-debian`: ZFS snapshot, upgrade, reboot, verify |
| GitLab, one required stop | when due | set the version in `proxmox-gitlab-debian.yml`, then `BACKUPS_CONFIRMED=yes make updates-gitlab VERSION=<v>` (after `gitlab-backup create` and a ZFS snapshot of `ssd/gitlab`, `ssd/container-registry`) |
| NixOS hosts and the proxmox container | monthly | `nix flake update` on a branch; `make deploy-container`, then deploy `xcloud-postgres` and `xcloud-caddy` one at a time, then restart `prometheus-smokeping-exporter` |
| Proxmox host + TrueNAS | quarterly, ~12 min outage | `make updates-proxmox CMD=` `check`, `snapshot`, `upgrade`, `dkms-gate`, `shutdown-guests` (the container and VM 110), (TrueNAS UI update), `shutdown-truenas`, `reboot`, `start-guests`, `verify`. Outage steps need `CONFIRM=yes` |
| Snapshots | weekly | `make updates-snapshots CMD=prune` |

Gotchas:
- Caddy `hash mismatch ... caddy-src-with-plugins`: put the `got:` hash in `config/caddy-package.nix`.
- After `xcloud-postgres` moves glibc, check `PostgresCollationVersionMismatch`
  and reindex ([postgres.md](../services/postgres.md)) before any GitLab stop.
- Rotated vendor APT key: verify the fingerprint upstream, then update the
  sha256 in `inventory/group_vars/all.yml` or `ansible/roles/apt_repos`.
- Restore the GitLab guest root: stop the VM, `zfs clone` its `pre-update-*` snapshot
  via `qm guest exec 100`, copy the raw file back, destroy the clone.
