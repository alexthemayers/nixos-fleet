---
status: accepted
date: 2026-11-14
---

# Rustfin on the applications guest is tailnet-only with Keycloak SSO

## Context and Problem Statement

[ports/rustfin](https://gitlab.alexmayers.co.za/ports/rustfin) v0.3.0
publishes a registry image and documents a Podman run with a sidecar
Postgres and a localhost publish
([deployment.md](https://gitlab.alexmayers.co.za/ports/rustfin/-/blob/v0.3.0/docs/deployment.md)).
Where should the first fleet install live, how is it reached, and how does
sign-in work?

## Decision Drivers

* Match neighbouring apps: rootless Podman on
  `proxmox-applications-debian`, Postgres on `xcloud-postgres`
* No public edge until an operator asks for one
* Keycloak is the fleet IdP; rustfin already speaks the jellyfin-plugin-sso
  OIDC routes
* Jellyfin already binds `:8096` on this guest

## Considered Options

* Sidecar Postgres and compose as in upstream deploy notes
* Public Caddy vhost plus oauth2-proxy
* Tailnet-only unit on `:8097` with Keycloak OIDC and hub Postgres

## Decision Outcome

Chosen option: "Tailnet-only unit on `:8097` with Keycloak OIDC and hub
Postgres", because it reuses the guest and database patterns and keeps the
API off the WAN until a later edge decision.

1. Image pin: `registry.alexmayers.co.za:443/ports/rustfin` by digest for
   `v0.3.0`. Pull uses a `read_registry` deploy token in
   `secrets/proxmox-applications-debian`.
2. Listen `0.0.0.0:8097`. No `fleet.apps` edge. Internal blackbox only.
3. `RUSTFIN_OIDC_*` points at `identity.alexmayers.co.za` realm `master`,
   client `rustfin`, public origin
   `http://proxmox-applications-debian:8097`.
4. Library is `/mnt/nfs/media/movies`. jellyfin-web is extracted from the
   pinned Jellyfin image into `/var/lib/rustfin/jellyfin-web`, refreshed
   when the digest stamp changes. No `renderD128` until rustfin
   transcodes (v0.3.0 returns 501). PgBouncer uses session mode sized to
   sqlx's default pool of 10.

### Consequences

* Good, because deploy matches Vaultwarden / Vikunja shape
* Good, because SSO is the same Keycloak the rest of the fleet uses
* Bad, because clients must use MagicDNS `:8097`, not a public name
* Bad, because a new Keycloak client and the Postgres role are operator
  steps before the first successful start

## Validation

`fleet.apps.rustfin.probe.internal` is true and the blackbox job lists
`http://proxmox-applications-debian:8097`. After apply,
`curl -fsS http://proxmox-applications-debian:8097/System/Ping` returns
`Jellyfin Server`. `make check-secrets-keys` lists the rustfin keys.

## Pros and Cons of the Options

### Sidecar Postgres

* Bad, because the hub already owns app databases and backups

### Public Caddy vhost

* Bad, because the operator asked for no edge on this install

### Tailnet-only + Keycloak (chosen)

* Good, because reachability matches media-automation peers
* Bad, because OIDC redirect URIs are MagicDNS-bound until an edge exists

## More Information

[rustfin.md](../services/rustfin.md),
[proxmox-applications-debian.md](../services/proxmox-applications-debian.md).
