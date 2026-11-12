---
status: accepted
date: 2026-11-12
---

# Prometheus UI is public behind per-vhost forward-auth

## Context and Problem Statement

Prometheus listens on `proxmox-observability-debian:9090` with the admin
and lifecycle APIs off. The public name was removed with the old edge
layout, so `https://prometheus.alexmayers.co.za` had no vhost. Grafana
already queries `127.0.0.1:9090` on that guest. Should the UI be public
again, and what sits in front of it?

## Decision Drivers

* Prometheus has no login of its own. A public vhost without a gate
  publishes the query API.
* oauth2-proxy stays per vhost
  ([2026-08-29-oauth2-proxy-coverage](2026-08-29-oauth2-proxy-coverage.md)).
* `/-/quit` and `/-/reload` must stay closed. The unit has no
  `--web.enable-lifecycle` or `--web.enable-admin-api`.

## Considered Options

* Public vhost with `edge.auth = "forward"`
* Public vhost with no oauth2-proxy
* Leave the UI on the tailnet

## Decision Outcome

Chosen option: "Public vhost with `edge.auth = "forward"`", because a
Keycloak session is the only login Prometheus can have. Alertmanager
stays tailnet-only. Lifecycle and admin APIs stay disabled.

### Consequences

* Good, because the browser UI is the same oauth2-proxy gate as budget
  and paperless, and Blackbox still probes with its bypass token.
* Bad, because any Keycloak user who passes that gate can run PromQL
  against the whole TSDB. The query API is not a separate bearer path.

## Validation

`fleet/apps/prometheus.nix` and the `blackbox_http` target. After
`xcloud-caddy` switches, an anonymous request redirects to
`auth.alexmayers.co.za`.

## Pros and Cons of the Options

### Public vhost with `edge.auth = "forward"`

* Good, because the query API and the UI share one gate.
* Bad, because headless clients have no cookie-less path.

### Public vhost with no oauth2-proxy

* Good, because the tailnet URL and the public URL would be the same.
* Bad, because anyone on the internet could query and read targets.

### Leave the UI on the tailnet

* Good, because the TSDB stays off the public resolver.
* Bad, because the name the operator added does nothing.

## More Information

[prometheus.md](../services/prometheus.md). Grafana's own UI is unchanged
([2026-11-05-grafana-api-bearer-bypass](2026-11-05-grafana-api-bearer-bypass.md)).
