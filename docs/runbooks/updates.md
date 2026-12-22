# Updates

Updates are manual, after the 02:00/03:00 backups. Check first: `make updates-status`
and the Grafana `updates` dashboard.

> - Don't reboot the host unless every DKMS module built for the new kernel
>   (`CMD=dkms-gate`).

| What | When | How |
|---|---|---|
| NixOS hosts and the proxmox container | monthly | `nix flake update` on a branch; `make deploy-container`, then deploy `xcloud-caddy`, then restart `prometheus-smokeping-exporter`. A new kernel needs a reboot of `xcloud-caddy` (`HostRebootRequired`) |
| Proxmox host: Debian security | nightly, automatic | `unattended-upgrades` (Debian-Security only, no reboots; `roles/system`) |
| Proxmox host | quarterly, ~12 min outage | `make updates-proxmox CMD=` `check`, `upgrade`, `dkms-gate`, `shutdown-guests` (the container), `reboot`, `start-guests`, `verify`. Outage steps need `CONFIRM=yes` |
| GitLab packages (`packages/gitlab`) | each GitLab release | `make update-gitlab VERSION=<x.y.z>` (default latest), `make fmt`, then `make deploy-container`. New minors can break nixpkgs' patches: fix them in `packages/gitlab`. A checksum `Fail:` from yarn-berry-fetcher: check what real Yarn 4 writes for that package before touching the patch in `packages/gitlab/default.nix` |

Gotchas:
- Caddy `hash mismatch ... caddy-src-with-plugins`: put the `got:` hash in `config/caddy-package.nix`.
- After a flake update moves glibc, check `PostgresCollationVersionMismatch`
  and reindex ([postgres.md](../services/postgres.md)) before the next GitLab bump.
- Rotated vendor APT key: verify the fingerprint upstream, then update the
  sha256 in `ansible/roles/apt_repos`.
- The host's `/` (68G) holds the Nix store. A day of container deploys can leave
  ~35 GiB dead, and the build fills `/` faster than auto-GC frees it: `nix-store --gc` first.
- `xcloud-caddy` (15G root) needs ~3 GiB free for a nixpkgs bump. If short, delete its
  generations on older nixpkgs (`nix-env -p /nix/var/nix/profiles/system --delete-generations N...`), then `nix-store --gc`.
