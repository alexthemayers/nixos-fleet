# Edge: Caddy and oauth2-proxy (`xcloud-caddy`)

Module: `services/caddy.nix`, `services/oauth2-proxy.nix`. Every vhost is
generated from `fleet/apps/*.nix`; to move an app, change its `host`.

- TLS terminates here. Apps in the proxmox container are dialled at
  `proxmox:<port + 10000>`, the container's compressing Caddy
  (`services/compress-proxy.nix`); other upstreams at `<host>:<port>`.
- Compressed twice: here for the client, in the container for the tailnet leg.
- Fits 1 vCPU / 1 GB (tested with `mem=1G`, 2026-12-26). Keep the 15 GB disk.
- No WAF. `read_body` is 1 h for big registry layers. Rate limits per client
  IP; Vaultwarden's token endpoint is 100/min.
- oauth2-proxy (`:4180`, callback `auth.alexmayers.co.za`) is opt-in per vhost:
  Grafana (hybrid, plus a Bearer `/api/*` bypass), Prometheus (group
  `grafana admin`), budget, Tdarr, wger (with `publicPaths`/`bearerPaths`),
  and Sonarr/Radarr/Lidarr/Bazarr with `edge.levels`: reader = GET, editor = any
  method, admin = also `adminPaths`. Sessions: local Redis. Cookie domain `.alexmayers.co.za`.
- `/admin*` on `identity` and `vaultwarden`, and the metrics of Jellyfin, Vikunja
  and ntfy, are refused unless the source is `100.64.0.0/10`.

Gotchas:
- Identity's health check uses `/health/ready` on `:9000` only. Don't fail
  that upstream on 5xx from `/token`: one mapper bug would 503 all SSO.
- Immich has no health check and retries the dial for 45 s: a check would
  502 everything while `immich-server` restarts.
- Caddy exports no `caddy_tls_*`; 5xx is on
  `caddy_http_request_duration_seconds_count{code}`.
- The container's Caddy passes the edge's `X-Forwarded-For` through, so apps
  see the client, but from `127.0.0.1`: an app's trusted-proxy list needs it
  (Hermes, Jellyfin `KnownProxies`).
