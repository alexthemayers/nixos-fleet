# Observability

In the [proxmox container](proxmox-container.md), state in `/var/lib`.
Module: `services/observability.nix`; config files in `observability/`.

| Piece | Port | Notes |
|---|---|---|
| Prometheus | 9090 | 62 d TSDB, no remote-write. Public UI `prometheus.alexmayers.co.za`, forward-auth group `grafana admin` |
| Alertmanager | 9093 | tailnet only; one webhook per group to `alertmanager-ntfy` (`127.0.0.1:8095`) |
| ntfy | 2586 | `ntfy.alexmayers.co.za`, SQLite; user `alertmanager` is write-only on topic `alerts`; JSON `priority` is an integer |
| Loki | 3100 | 62 d filesystem store, tailnet only, no auth (pushes must not set `X-Scope-OrgID`) |
| Grafana | 3000 | `grafana.alexmayers.co.za`; DB on `xcloud-postgres`; Keycloak OIDC (`grafana:read` → Viewer, group `grafana admin` → GrafanaAdmin) behind hybrid forward-auth; Bearer `/api/*` bypass for MCP |
| blackbox | 9115 | public probes carry `X-Blackbox-Token` (`oauth2-proxy/blackbox_token`) |
| graphite exporter | 9109 in / 9108 out | TrueNAS pushes Graphite; mapping in `graphite-mapping.yml`; series `job="truenas"` |
| Tailscale exporter | 9250 | needs a valid OAuth client in `tailscale/exporter_env` |
| Vector | 9598 | every host ships journald to Loki; shared pipeline in `config/vector/` |

Every host runs node (9100), systemd (9558) and Vector exporters. The Proxmox
host adds smartctl (9633) and textfiles for hardware, the iGPU and TrueNAS
pools; the container adds its own systemd exporter on 9559.

Gotchas:
- A unit over `MemoryHigh` is throttled, not killed: systemd says active and
  `up` stays 1 while it serves nothing. `UnitMemoryThrottled` and
  `HostMemoryStalled` catch this; Grafana `fleet-unit-memory`.
- Before adding a `metric_relabel_configs` drop, grep every rule and dashboard
  `expr` for the name. Relabel regexes are anchored, so add a trailing `.*`
  for histogram children.
- Dashboards: prefer community JSON, rewritten to datasource
  `PBFA97CFB590B2093`; fleet-authored ones go in `observability/dashboards/fleet/`.
