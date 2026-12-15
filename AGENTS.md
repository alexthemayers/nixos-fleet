# nixos-fleet

Homelab. `proxmox` (Debian with Proxmox's kernel, `ansible/`) holds the ZFS pools and runs the
NixOS container `proxmox` (`hosts/proxmox`) with every app, GitLab and Postgres included. `xcloud-caddy` and
`gaming` are flake hosts. See `docs/decisions.md` and `docs/deployments.md`.

## Keep it simple
- Write code a five-year-old could follow: plain names, few layers, no helper
  until it is used twice.
- Delete; don't deprecate. Git history is the archive.
- Home server: no uptime guarantees. Prefer one simple cutover with downtime
  over staged migrations.
- Prove changes against the real system (`--check --diff`, dry-activate, curl,
  query Prometheus). Don't write tests for scripts or config, or checkers.
- CI is `make ci`: fmt check, `nix flake check`, ansible-lint, shellcheck. Don't add gates.
- Apps use the shared Postgres if they support it: `database` in `fleet/apps/*.nix` (eval fails without).

## Docs
- Say only what the code can't: where data lives, how to restore, gotchas, external
  dependencies. One file per service, 30 lines max. Runbooks only for disaster recovery.
- When something stops running, delete its doc in the same change.
- A surprising decision: one line + why in `docs/decisions.md`.
- Behaviour change: update the one doc that covers it, in the same change.
- Tdarr's flow is `services/tdarr/`, not its UI (a deploy overwrites it): reflect every change in `docs/services/tdarr.md`.
- Keep this file under 60 lines.

## Git
- Don't commit or push unless asked in that turn. The operator is the only
  author: no co-author trailers.
- Before work: fetch, update `main`, branch from it.
- Done means `make fmt` and `nix develop -c make ci` pass, in the git
  checkout (never the rsync deploy copy).

## Deploy
- x86 Nix builds run on `root@proxmox` over `ssh -A`, never from the
  laptop or `gaming` (`docs/deployments.md`).
- Deploy only the host you changed. Merging doesn't deploy.
- After a switch, restart changed units that have `restartIfChanged = false`,
  then read their journal.
- Roll back with `system-N-link/bin/switch-to-configuration switch`;
  `nixos-rebuild --rollback` is broken.

## Secrets
- Never in the Nix store, docs, commits or command lines. sops per host in
  `secrets/<host>/`, injected via sops templates / `EnvironmentFile`.

## Monitoring
- New services get scraped. Alerts are quiet and actionable: check the
  PromQL against live Prometheus (`proxmox:9090`).
- When a fix exposes a silent failure, add an alert for it.
- Every long-running service restarts itself: `Restart=on-failure` at least.

## Landmines
- Keycloak: never empty `parent_group` (top level is a single space). `/admin` needs a tailnet source IP.
- Router: reboot only when asked in that turn, with `make reboot-router`.
  One login attempt. Never between 01:30 and 05:30.
- Substituters: `cache.nixos.org` only, no Attic. Nix eval sees only tracked files.
- ZFS: never set `recordsize` above 512K: 1M records burst I/O buffers to 72 GiB.
- Video transcoding never runs on the CPU, tests included: decode and encode on the iGPU (QSV/VAAPI).
