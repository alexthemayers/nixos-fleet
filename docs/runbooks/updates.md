# Updates

Updates are manual, after the 02:00/03:00 backups. Check first: `make updates-status`
and the Grafana `updates` dashboard.

> - Never `--tags packages` on the host playbook: it runs a full dist-upgrade.
> - Don't reboot the host unless every DKMS module built for the new kernel
>   (`CMD=dkms-gate`).

| What | When | How |
|---|---|---|
| NixOS hosts and the proxmox container | monthly | `nix flake update` on a branch; `make deploy-container`, then deploy `xcloud-postgres` and `xcloud-caddy` one at a time, then restart `prometheus-smokeping-exporter` |
| Proxmox host: Debian security | nightly, automatic | `unattended-upgrades` (Debian-Security only, no reboots; `roles/system`) |
| Proxmox host | quarterly, ~12 min outage | `make updates-proxmox CMD=` `check`, `upgrade`, `dkms-gate`, `shutdown-guests` (the container), `reboot`, `start-guests`, `verify`. Outage steps need `CONFIRM=yes` |
| GitLab packages (`packages/gitlab`) | each GitLab release | `make update-gitlab VERSION=<x.y.z>` (default latest), `make fmt`, then `make deploy-container`. New minors can break nixpkgs' patches: fix them in `packages/gitlab` |

Gotchas:
- Caddy `hash mismatch ... caddy-src-with-plugins`: put the `got:` hash in `config/caddy-package.nix`.
- After `xcloud-postgres` moves glibc, check `PostgresCollationVersionMismatch`
  and reindex ([postgres.md](../services/postgres.md)) before the next GitLab bump.
- Rotated vendor APT key: verify the fingerprint upstream, then update the
  sha256 in `ansible/roles/apt_repos`.
