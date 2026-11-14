# Rustfin

Jellyfin API-compatible media server from
[ports/rustfin](https://gitlab.alexmayers.co.za/ports/rustfin). It runs on
**`proxmox-applications-debian`**. Upstream deploy notes:
[deployment.md](https://gitlab.alexmayers.co.za/ports/rustfin/-/blob/v0.3.0/docs/deployment.md).
Fleet choice: [2026-11-14-rustfin-tailnet-keycloak](../adr/2026-11-14-rustfin-tailnet-keycloak.md).

## Overview

Pinned image `registry.alexmayers.co.za:443/ports/rustfin` at digests for
release tags (currently **v0.3.0**). Rootless Podman unit `rustfin.service`.
Postgres is on `xcloud-postgres`. There is **no** public Caddy vhost.

## Networking and Ports

- **Listen**: `0.0.0.0:8097` (Jellyfin already owns `:8096` on this guest).
- **Reachability**: tailnet only. Open
  `http://proxmox-applications-debian:8097/` (web) or
  `http://proxmox-applications-debian:8097/System/Ping`.
- **Firewall**: guest nftables trusts `tailscale0`; no edge proxy.

## Secrets

In `secrets/proxmox-applications-debian/secrets.yaml` (alex-only):

| Key | Use |
|-----|-----|
| `postgres/rustfin_password` | `RUSTFIN_DATABASE_URL` (same value on `xcloud-postgres`) |
| `rustfin/server_id` | Stable `RUSTFIN_SERVER_ID` across restarts |
| `rustfin/seed_password` | First-boot admin password for `RUSTFIN_SEED_USERNAME` |
| `rustfin/oidc_client_secret` | Keycloak confidential client |
| `registry/ports_rustfin/username` | GitLab deploy token user for the image pull |
| `registry/ports_rustfin/token` | Deploy token (`read_registry` on `ports/rustfin`) |

Edit with `make edit-secrets HOST=proxmox-applications-debian` and
`make edit-secrets HOST=xcloud-postgres`.

## Database

- **Host**: `xcloud-postgres:5432` (PgBouncer)
- **Database/User**: `rustfin`
- **Pool**: `pool_size=3` / `max_db_connections=3`
- Migrations run on process start

## Configuration

Env file `/etc/rustfin.env` (root:rustfin `0640`):

- `RUSTFIN_LIBRARY_PATH=/media` → host `/mnt/nfs/media/movies` (read-only)
- `RUSTFIN_WEB_DIR=/web` → `/var/lib/rustfin/jellyfin-web` (copied once from
  the pinned Jellyfin 12.4 image)
- `RUSTFIN_SEED_USERNAME=alex`
- Keycloak:
  `RUSTFIN_OIDC_ISSUER=https://identity.alexmayers.co.za/realms/master`,
  client id `rustfin`,
  `RUSTFIN_OIDC_PUBLIC_ORIGIN=http://proxmox-applications-debian:8097`

SSO start URL (no button on the pinned web login):
`http://proxmox-applications-debian:8097/sso/OID/start/keycloak`.

## Keycloak client (operator)

Create a confidential OpenID client `rustfin` in realm `master`:

1. Valid redirect URI:
   `http://proxmox-applications-debian:8097/sso/OID/redirect/keycloak`
2. Client authentication on; set the secret to the value in
   `rustfin/oidc_client_secret`
3. Standard flow on; assign scopes `openid` and `profile`

## Memory

`MemoryHigh` 1536M, `MemoryMax` 2G
([memory.md](../memory.md)). Shares `renderD128` with Jellyfin and Tdarr;
do not run a heavy encode while those units already own the GPU.

## Apply

Postgres role and pool first, then the guest:

```bash
make deploy-host HOST=xcloud-postgres
ANSIBLE_ARGS='--tags rustfin' make deploy-debian-guest
```

Blackbox target:
`make deploy-debian-observability` (or the observability scrape apply).

## Alerting

`EndpointDown` on `probe_success` for
`http://proxmox-applications-debian:8097`. Unit failure and crash-loops
come from the systemd exporter. Dashboard: `fleet-blackbox`.
