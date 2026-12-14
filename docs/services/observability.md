# Observability

In the [proxmox container](proxmox-container.md), state in `/var/lib`.
Module: `services/observability.nix`; config files in `observability/`.

| Piece | Port | Notes |
|---|---|---|
| Prometheus | 9090 | 62 d TSDB, no remote-write. Public UI `prometheus.alexmayers.co.za`, forward-auth group `grafana admin` |
| Alertmanager | 9093 | tailnet only; one webhook per group to `alertmanager-ntfy` (`127.0.0.1:8095`) |
| ntfy | 2586 | `ntfy.alexmayers.co.za`, Postgres DB `ntfy-sh` (users, ACLs, message cache); user `alertmanager` is write-only on topic `alerts`; JSON `priority` is an integer |
| Loki | 3100 | 62 d filesystem store, tailnet only, no auth (pushes must not set `X-Scope-OrgID`) |
| Grafana | 3000 | `grafana.alexmayers.co.za`; DB in the container's Postgres; Keycloak OIDC (`grafana:read` → Viewer, group `grafana admin` → GrafanaAdmin) behind hybrid forward-auth, auto-login (local admin form: `/login?disableAutoLogin=true`); Bearer `/api/*` bypass for MCP |
| blackbox | 9115 | public probes carry `X-Blackbox-Token` (`oauth2-proxy/blackbox_token`) |
| Tailscale exporter | 9250 | needs a valid OAuth client in `tailscale/exporter_env` |
| Vector | 9598 | every host ships journald to Loki (`config/vector/`). Labels: `host`, `service` (unit name, instance dropped), `container`. The line is the app's own (logfmt becomes JSON); `level` (from the app's own), `unit`, `ident` are structured metadata: `{service="x"} | level="error"`. Secrets redacted. Grafana `logs` |

Every host runs node (9100), systemd (9558) and Vector exporters. The host adds smartctl
(9633), ZFS and hardware/iGPU textfiles; the container adds systemd (9559) and, on loopback,
exportarr (9707-9711), qBittorrent (8090), Invidious' companion (8282) and Pinchflat (8945).

Gotchas:
- A unit over `MemoryHigh` is throttled, not killed: systemd says active and
  `up` stays 1 while it serves nothing (`UnitMemoryThrottled`,
  `UnitSwapping`, `HostMemoryStalled`; Grafana `unit-memory`).
- Before adding a `metric_relabel_configs` drop, grep every rule and dashboard
  `expr` for the name. Relabel regexes are anchored, so add a trailing `.*`
  for histogram children.
- Blackbox targets come from `fleet/apps` (`/etc/prometheus/probes-*.json`,
  label `service`); a service's `TargetDown` inhibits its probe and edge alerts.
- Dashboards: `dashboards/<concern>/` (Hosts, Storage, Network, Data, Apps, Monitoring).
