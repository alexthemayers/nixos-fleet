---
status: accepted
date: 2026-11-12
---

# Prometheus UI is public for the grafana admin group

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
* Grafana already treats group `grafana admin` as the operator role.
  Every realm user has `grafana:read`
  ([2026-09-07-grafana-sso-groups](2026-09-07-grafana-sso-groups.md)).
* `/-/quit` and `/-/reload` must stay closed. The unit has no
  `--web.enable-lifecycle` or `--web.enable-admin-api`.

## Considered Options

* Public vhost with forward-auth limited to group `grafana admin`
* Public vhost with forward-auth for every Keycloak user
* Public vhost with no oauth2-proxy
* Leave the UI on the tailnet

## Decision Outcome

Chosen option: "Public vhost with forward-auth limited to group
`grafana admin`", because Prometheus has no login and that group is
already the Grafana server-admin set. A Jellyfin-only account must not
read the TSDB. Alertmanager stays tailnet-only. Lifecycle and admin
APIs stay disabled.

The vhost sets `edge.auth = "forward"` and
`edge.allowedGroups = [ "grafana admin" ]`. Caddy sends that name as
`allowed_groups` on `/oauth2/auth`. Realm self-registration is off;
the group is the control, not the registration flag.

The `oauth2-proxy` Keycloak client emits group names on the `groups`
claim (`oidc-group-membership-mapper`, full path off). That mapper is
the same shape as the `jellyfin` client's and lives in the Keycloak
database, not in this repo. `oidc-groups-claim` is `groups`. A session
minted before the mapper has an empty groups list and is denied until
the user signs in again.

### Consequences

* Good, because the browser UI uses the same oauth2-proxy cookie as the
  other forward-auth vhosts, and only `grafana admin` passes this one.
* Good, because Blackbox still probes `/-/healthy` with its bypass
  token. `forwardAuth` in `services/caddy.nix` skips oauth2-proxy when
  `X-Blackbox-Token` matches `{$BLACKBOX_TOKEN}`
  ([blackbox-exporter.md](../services/blackbox-exporter.md)). The probe
  module wants a 2xx, so a redirect to the IdP is not a healthy result.
* Bad, because members of `grafana admin` can run PromQL against the
  whole TSDB. The query API is the same cookie gate.
* Bad, because `skip-jwt-bearer-tokens` still accepts a Bearer JWT from
  `https://identity.alexmayers.co.za/realms/master` with audience
  `grafana`. That token carries client roles on `roles`, not group
  names on `groups`, so `allowed_groups` denies it. There is no
  cookie-less path into this vhost.

## Validation

`fleet/apps/prometheus.nix` sets the group. Eval fails when the
Prometheus vhost is missing `forward` auth or `edge.allowedGroups`.
After `xcloud-caddy` switches, an anonymous request redirects to
`auth.alexmayers.co.za`.

## Pros and Cons of the Options

### Public vhost with forward-auth limited to group `grafana admin`

* Good, because the query API and the UI share one gate, and that gate
  matches the Grafana admin group.
* Bad, because a Bearer JWT with audience `grafana` is accepted by
  oauth2-proxy and then rejected: the grafana client does not emit
  `groups`.

### Public vhost with forward-auth for every Keycloak user

* Good, because any existing Keycloak session would open the UI.
* Bad, because `email-domain = "*"` plus `grafana:read` on
  `default-roles-master` would let Jellyfin-only users read targets
  and the TSDB. Grafana keeps those users at Viewer on purpose.

### Public vhost with no oauth2-proxy

* Good, because the tailnet URL and the public URL would be the same.
* Bad, because anyone on the internet could query and read targets.

### Leave the UI on the tailnet

* Good, because the TSDB stays off the public resolver.
* Bad, because the public name `prometheus.alexmayers.co.za` would not
  be served. That A record is at `ns1.host-h.net`, outside this repo.
  Removing the vhost later also needs that record removed there.

## More Information

[prometheus.md](../services/prometheus.md). Grafana's own UI is unchanged
([2026-11-05-grafana-api-bearer-bypass](2026-11-05-grafana-api-bearer-bypass.md)).
