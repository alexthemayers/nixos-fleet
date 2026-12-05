# Edge: Caddy and oauth2-proxy (`xcloud-caddy`)

Module: `services/caddy.nix`, `services/oauth2-proxy.nix`. Every vhost and
UDP listener is generated from `fleet/apps/*.nix` (`host`, `port`, `edge`).
Moving an app = change its `host`, deploy `xcloud-caddy`.

- TLS terminates here; upstreams are `<magicdns-host>:<port>` over the
  tailnet. UDP 27960/30000 go to the game servers via `caddy-l4`.
- Coraza WAF in DetectionOnly. Git smart HTTP skips it; the registry vhost
  sets `edge.waf = false` (layer uploads stalled in the scan); `read_body` is
  1 h for big layers.
- oauth2-proxy (`:4180`, callback `auth.alexmayers.co.za`) is opt-in per vhost:
  Grafana (hybrid, plus a Bearer `/api/*` bypass), Prometheus (group
  `grafana admin`), budget, paperless, proxmox, truenas. Sessions live in
  Redis on `xcloud-postgres:6379`. Cookie domain `.alexmayers.co.za`.
- `/admin*` on `identity` and `vaultwarden` is refused unless the source is
  `100.64.0.0/10`.
- Rate limits per client IP; Vaultwarden's token endpoint is 100/min.

Gotchas:
- Identity's health check uses `/health/ready` on `:9000` only. Don't fail
  that upstream on 5xx from `/token`: one mapper bug would 503 all SSO.
- Immich has no health check and retries the dial for 45 s: a check would
  502 everything while `immich-server` restarts.
- Caddy exports no `caddy_tls_*`; 5xx is on
  `caddy_http_request_duration_seconds_count{code}`.
