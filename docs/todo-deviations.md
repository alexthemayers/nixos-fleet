# Codebase deviations

This list used to be two unchecked boxes that were already the wrong picture of
the fleet (Keycloak `initialAdminPassword`, and two hand-rolled NFS wait loops).
Keep it short and true. Topology and product freezes live in
[adr/](adr/README.md) (topic index). How to tag claims: [how-to-audit.md](how-to-audit.md).

## Closed

- **No ZFS pool-health alert after Graphite lost `zfspool`** — closed
  ([#18](https://gitlab.alexmayers.co.za/nix/nixos-fleet/-/work_items/18)).
  `truenas-zpool-metrics` on `proxmox` reads `zpool list` through the guest
  agent; `TrueNASZpoolUnhealthy`, `TrueNASZpoolCheckFailing` and
  `TrueNASZpoolMetricStale` watch it. See
  [services/truenas-graphite-exporter.md](services/truenas-graphite-exporter.md).
- **Vikunja restarted every 3 minutes on `query_wait_timeout`** — fixed. Its
  default of 100 open connections outran the PgBouncer session pool of 3, so the
  `:00` cron jobs queued a client for 120 s and Vikunja exited. The apps role
  now caps `database.maxopenconnections` at the pool size, and
  `scripts/test_vikunja_pool.py` keeps the two equal. See
  [services/postgres.md](services/postgres.md).
- **Keycloak `initialAdminPassword = "admin"`** — gone. Bootstrap admin password
  comes from sops; `/admin*` on the identity vhost is gated to the tailnet.
- **Jellyfin / Actual Budget wait loops** — both mounts now use
  `fleet.waitForHost` (`wait-for-host-jellyfin`, `wait-for-host-actualbudget`),
  the same pattern as Paperless, Immich, Luanti, OpenArena, and GitLab.
- **`postgresqlBackup` verify file in `/run`** — fixed. `postStart` runs as
  `postgres` and cannot create `/run/postgresql-backup-verify.txt`, so the
  redirect failed and the unit exited 1 every night from 2026-08-26 on. The
  dumps still reached the off-host target; what never ran was the
  `find -delete` after it,
  so `/var/backup/postgresql` grew to 3.3G and filled the root disk to 86%.
  Now `RuntimeDirectory=postgresql-backup` and the scratch file is
  `$RUNTIME_DIRECTORY/verify.txt`. See [services/postgres.md](services/postgres.md).
- **`postgresqlBackup.timer` was not `Persistent`** — fixed. A reboot cleared the
  timer's last-trigger stamp, `systemd_timer_last_trigger_seconds` read 0, and
  `BackupTimerStale` paged on a healthy backup after the 2026-11-08 kernel
  reboot (the 02:00 dump had landed and passed `zstd -t`). The timer now sets
  `Persistent=true`, which also runs a dump the host slept through;
  `config/eval-guards.nix` fails evaluation without it. The alert stays
  until the next 02:00 run writes a stamp. See
  [services/postgres.md](services/postgres.md).
- **PgBouncer rejected Vikunja 2.8.0's `default_transaction_isolation`** —
  fixed. `ignore_startup_parameters` only listed `extra_float_digits` and
  `search_path`, so the container exited within 200 ms of every start with
  `FATAL: unsupported startup parameter`. The parameter is now ignored (the
  server default is read committed); `config/eval-guards.nix` fails evaluation
  if any of the three is dropped. See [services/postgres.md](services/postgres.md).
- **Prometheus kept running stale config and rules** — the observability role
  notified a `/-/reload` handler, but `prometheus.yml` and `rules.yaml` are
  bind-mounted as single files and `copy` writes a new inode, so the container
  never saw the update (still scraping `rpi4`, still on the pre-merge rules).
  Found on 2026-11-06 by comparing the container's inode and `rpi4` in
  `/api/v1/status/config`. The handler now restarts the unit;
  `test_check_prometheus_scrapes.py` fails if a reload handler returns.
- **Grafana dashboard prune used `copy: delete: true`** — `delete` is a
  `synchronize` option, so the observability role failed on the first real
  deploy while `ansible-lint --offline`, `--syntax-check` and `--check` all
  passed. The role now installs with `copy` and prunes by difference (`find`
  plus `file: absent`, guarded against an empty list), which also removes
  the stale Garage and Mimir dashboards. `scripts/check-ansible-module-args.py`
  checks every task argument against `ansible-doc` in `make ansible-lint`.
- **Registry caches on `proxmox-gitlab-debian` restart-looped unseen** — found
  during the 2026-11-06 deploy. The four cache units had failed every 5 s
  since 2026-11-05 (`pasta` denied its netns by AppArmor); they now publish
  through slirp4netns like the `apps` role. `host_vars` also pinned the
  group at gid 984, which is the `vector` group, instead of the live 980, so
  the role failed on `groupmod`. No alert fired because the Debian systemd
  exporters did not export `systemd_service_restart_total`;
  `--systemd.collector.enable-restart-count` is now set on the guests and the
  Proxmox host, and `test_check_alert_rules.py` fails if any exporter lacks it.

## Still a deviation (on purpose, for now)

Nothing in this file. Remaining High items that are product or topology
decisions (WAF DetectionOnly, oauth2-proxy coverage, Keycloak `realms/master`,
three hubs) are ADRs under [adr/](adr/README.md), not coding-standard slips.
