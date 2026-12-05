# Observability guest (`proxmox-observability-debian`, VM 111)

Debian 13 from `fleet.debian_guest` (`make debian-observability-check`,
`make deploy-debian-observability`). Retires in the move to the NixOS
container. Overview of the stack: [observability.md](observability.md).

- Rootless Podman with host networking, images pinned by digest in
  `roles/observability/defaults/main.yml`: Prometheus, Loki, Grafana,
  Alertmanager, ntfy, blackbox, graphite and Tailscale exporters. Vector, node
  and systemd exporters are native.
- State is on the root disk (TrueNAS NFS raw file): `/var/lib/prom` (62 d),
  `/var/lib/loki` (62 d), `/var/lib/grafana`, `/var/lib/ntfy-sh` (SQLite),
  `/var/lib/alertmanager`. Grafana's database is on `xcloud-postgres`.
- Config is committed in `roles/observability/files/` (`prometheus.yml`,
  `rules.yaml`, `alertmanager.yml`, `graphite-mapping.yml`, `dashboards/`).

Gotchas:
- Prometheus is restarted, not reloaded, on change: its config is a
  single-file bind mount, so `/-/reload` reads the old inode.
- Each Podman unit adds ~50 MiB to its cgroup; exporters below 128M
  `MemoryHigh` throttle to a standstill.
- The Tailscale exporter crash-loops on an invalid OAuth client in
  `tailscale/exporter_env`; that file must reach `podman --env-file` unquoted.
