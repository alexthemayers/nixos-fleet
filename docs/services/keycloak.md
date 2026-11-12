# Keycloak Identity Provider Service Configuration

This document describes the deployment and configuration details of the **Keycloak** service in the `nixos-fleet`
infrastructure.

## Overview

Keycloak handles identity management and OIDC single sign-on (SSO) authentication across all services in the fleet. It
runs on **`proxmox-applications-debian`** only (`cache=local`, no JGroups)
([no internal LB](../adr/2026-09-07-no-internal-lb.md)).

## Networking and Ports

- **Internal Port**: `7777` (TCP)
- **Public Domain**: `https://identity.alexmayers.co.za` (reverse proxied via Caddy).
- **Failover / Clustering**: none. Edge Caddy proxies `proxmox-applications-debian:7777`
  with a health check on `/health/ready` (management port `9000`).
- **Admin console**: see [Accessing the admin console](#accessing-the-admin-console).
  `/admin*` is CIDR-gated to `100.64.0.0/10` on the edge Caddy. The public
  login (`https://identity.alexmayers.co.za`) stays reachable. Blackbox on
  `proxmox-observability` probes OIDC discovery, not `/admin*`
  ([prometheus.md](prometheus.md)).

## Accessing the admin console

URL: **`https://identity.alexmayers.co.za/admin`**

Edge Caddy (`services/caddy.nix`) `abort`s any request whose path is `/admin*` unless `remote_ip` is in
`100.64.0.0/10` (Tailscale CGNAT). There is **no** oauth2-proxy on this vhost: Keycloak *is* the IdP, so
forward-auth cannot sit in front of it. The gate is source IP only.

```
laptop  --public DNS-->  xcloud-caddy WAN   -->  abort (not 100.64/10)
laptop  --tailnet IP-->  xcloud-caddy :443  -->  Keycloak :7777
```

**Tailscale being connected is not enough.** Public DNS for `identity.alexmayers.co.za` points at
`xcloud-caddy`'s WAN address. The TCP session then originates from your ISP address, Caddy sees a public
`remote_ip`, and the connection is reset. The laptop's tailnet IP is unused unless the name resolves to
the tailnet.

Ways that work:

1. **Pin the name to `xcloud-caddy`'s tailnet IPv4 on the laptop** so the browser
   session originates in `100.64.0.0/10` while Tailscale is up. Do not point the
   name at an apps guest: TLS and the CIDR check both terminate on
   `xcloud-caddy`. Look the address up; do not copy a stale CGNAT IP from an
   old note:

   ```bash
   tailscale ip -4 xcloud-caddy
   ```

   Then either:

   - **`/etc/hosts`** (local, no Tailscale admin change). Append
     `<that-ipv4> identity.alexmayers.co.za`. Keep Tailscale connected and open
     the URL. `dig` queries public DNS and **ignores** `/etc/hosts`; a WAN A
     record from `dig +short` does not mean the pin failed. Confirm the OS
     resolver instead (`ping identity.alexmayers.co.za` or, on macOS,
     `dscacheutil -q host -a name identity.alexmayers.co.za`). Chrome "Use
     secure DNS" and Firefox DNS over HTTPS also bypass `/etc/hosts`; turn
     those off for this profile or use Safari. Remove the hosts line to return
     to public DNS.
   - **Split DNS** (Tailscale admin console, not this repo): the same A record,
     fleet-wide, so every node with Tailscale up sources from `100.64.0.0/10`.

2. **SOCKS through a fleet node**:
   ```bash
   ssh -D 1080 root@proxmox-applications-debian
   ```
   Point the browser at `socks5://127.0.0.1:1080` (or `socks5h` so DNS also goes through the proxy) and
   open the URL. The edge then sees the node's `100.64.0.0/10` address.
3. **Browse on a fleet node** that already has a desktop/browser on the tailnet (`gaming` or another
   desktop on the tailnet).

Login is Keycloak user **`admin`**. The password is `keycloak/bootstrap_admin_password` in
`secrets/proxmox-applications-debian/secrets.yaml`. Edit with
`make edit-secrets HOST=proxmox-applications-debian`. Changing that sops key does **not** rotate an
existing database user; it only affects bootstrap of a new realm.

The operational realm is `realms/master`
([adr/2026-08-29-keycloak-master.md](../adr/2026-08-29-keycloak-master.md)).

## Secrets Management

- **`postgres/keycloak_password`**: Password to authenticate connection requests to the PostgreSQL database.
- **`keycloak/bootstrap_admin_password`**: Password for the initial `admin` account. This is delivered through a sops
  template as `KC_BOOTSTRAP_ADMIN_PASSWORD` in an `EnvironmentFile`, **not** via `services.keycloak.initialAdminPassword`
  — that option writes the password into a world-readable file in the Nix store.

## Database Integration

Keycloak connects to the central PostgreSQL database instance:

- **Host**: `xcloud-postgres`
- **Database/User**: `keycloak`
- **Port**: `5432` (PgBouncer)
- **SSL**: Disabled locally (`useSSL = false`).
- **Boot**: `fleet.waitForHost.keycloak-postgres` waits up to 600s for `xcloud-postgres:5432` before `keycloak.service`
  starts. If Keycloak then exits, systemd `Restart=always` (no start limit) crashloops it rather than leaving SSO down.

## Key Configurations

- **SSO Reverse Proxy Mapping**: Configured with `proxy-headers = "xforwarded"` to parse reverse proxy headers
  correctly.
- **Log Format**: Forwards standard outputs as JSON (`log-console-output = "json"`).
- **Clustering**: Single Keycloak on `proxmox-applications-debian` (no
  second apps node). JGroups bind-to-tailscale0 settings from the old
  two-node layout are not required for the Debian guest.
- **Endpoints**: Exposes `/health` (on port `9000`) and prometheus `/metrics` natively.
- **Admin**: Sets up a default seed user `admin`. The password is
  `keycloak/bootstrap_admin_password` in sops. Changing that secret does **not**
  rotate an existing database user; it only affects bootstrap. There is no
  oauth2-proxy on this vhost (Keycloak is the IdP). See
  [adr/2026-08-29-keycloak-master.md](../adr/2026-08-29-keycloak-master.md).
- **Jellyfin roles**: `jellyfin:read` is a child of
  `default-roles-master`, so every realm user has library access.
  Group `jellyfin admin` maps to `jellyfin:admin` for the dashboard. The
  `jellyfin` client emits those client roles on the OIDC `roles` claim.
  See [jellyfin.md](jellyfin.md) and
  [adr/2026-09-04-jellyfin-sso-groups.md](../adr/2026-09-04-jellyfin-sso-groups.md).
- **Grafana roles**: same pattern. `grafana:read` is a child of
  `default-roles-master` (`Viewer`). Group `grafana admin` maps to
  `grafana:admin` (`GrafanaAdmin`). The `grafana` client emits those
  client roles on the OIDC `roles` claim. See [grafana.md](grafana.md)
  and
  [adr/2026-09-07-grafana-sso-groups.md](../adr/2026-09-07-grafana-sso-groups.md).
- **oauth2-proxy groups**: client `oauth2-proxy` has a group-membership
  mapper named `groups` (`oidc-group-membership-mapper`, full path off).
  Access token, ID token, and userinfo carry group names on the `groups`
  claim. That is the claim Prometheus forward-auth checks
  (`allowed_groups=grafana admin`). The grafana client's `roles` claim
  does not satisfy it. The mapper is the same shape as the `jellyfin`
  client's and lives in the Keycloak database. After adding or changing
  it, restart `keycloak.service` so the local cache reloads. A session
  minted before the mapper has no groups until the user signs in again.
  Realm `registration_allowed` is false.
- **Group `parent_group`**: Keycloak's top-level sentinel is a **single
  space** (`' '`, `GroupEntity.TOP_PARENT_ID`). That is not corruption.
  `getParentId()` maps the space to null and token minting is fine.
  An **empty string** is a dangling parent: `UserAttributeMapper`
  walks it, `getGroupById("")` is null, and `/token` NPEs
  (`group.getAttributeStream` because `group` is null). That 500
  breaks oauth2-proxy, Grafana, and the admin console login (same
  endpoint). Never `btrim` parent_group to `''`. Restore with
  `UPDATE keycloak_group SET parent_group = ' ' WHERE btrim(parent_group) = '';`
  then restart `keycloak.service` (local Infinispan cache). Check with
  `length(parent_group)` and `encode(convert_to(parent_group,'UTF8'),'hex')`
  on `keycloak_group` (top-level rows are `len=1`, `hex=20`).

## Alerting

Rules live in the `keycloak` group in
[`roles/observability/files/rules.yaml`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml).
Dashboard: `fleet-keycloak` (Micrometer
`http_server_requests_seconds_*`, `jvm_memory_used_bytes`, Infinispan
`vendor_*`). JVM heap is unbounded; see [memory.md](../memory.md).

| Alert | Catches |
|---|---|
| `KeycloakServerErrorRate` | `outcome="SERVER_ERROR"` above 5% |
