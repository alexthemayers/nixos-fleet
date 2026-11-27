# Paperless-ngx Service Configuration

This document describes the deployment and configuration details of the **Paperless-ngx** document management service in
the `nixos-fleet` infrastructure.

## Overview

Paperless-ngx archives, indexes, and performs OCR on scanned documents. It runs on
**`proxmox-applications-debian`** only. A previous apps-2 web replica was not in the load
balancer and is no longer imported.

## Networking and Ports

- **Internal Port**: `28981` (TCP)
- **Public Domain**: `https://paperless.alexmayers.co.za` (reverse proxied via Caddy).
- **Allowed hosts**: from 3.5.0, `PAPERLESS_URL` limits Django's allowed hosts to the public
  name and `localhost`. Caddy's active health check (`/accounts/login/`) sends the upstream
  name as `Host`, so `/etc/paperless.env` also sets
  `PAPERLESS_ALLOWED_HOSTS=proxmox-applications-debian`.

## Secrets Management

- **`postgres/paperless_password`**: Password to connect to PostgreSQL database on xcloud-postgres.
- **`paperless/admin_password`**: Password for the seed admin account.
- **`paperless/client_secret`**: OIDC client secret for Keycloak SSO integration.

Secrets are rendered into `paperless.env` using `sops.templates` and loaded as service environments.

## Database Integration

Paperless connects to the central PostgreSQL database instance:

- **Host**: `xcloud-postgres`
- **Database/User**: `paperless`
- **Port**: `5432` (PgBouncer)

## Storage and NFS Mounts

Paperless stores files directly on the NAS:

- **NFS Share**: `truenas-scale:/mnt/ssd/paperless` is mounted to `/mnt/nfs/paperless` (and configured as paperless
  `dataDir`).
- **Wait Service**: Mount depends on `wait-for-host-paperless.service` to prevent boot blocks if NAS connection is slow.
- **Directory Initialization**: A custom helper service `paperless-create-dirs` runs before the main paperless services
  start (consumer, scheduler, task-queue, web-server) to initialize subdirectories:
    - `/mnt/nfs/paperless/consume` (document drop/import directory)
    - `/mnt/nfs/paperless/media` (document storage directory)
- **Sandboxing**: Each paperless systemd service contains a `RequiresMountsFor = [ "/mnt/nfs/paperless" ]` block.

## Key Configurations

- **Keycloak SSO Integration**: Authentication uses Django `allauth` generic OpenID Connect providers:
    - **Issuer**: `https://identity.alexmayers.co.za/realms/master/.well-known/openid-configuration`
    - **Client ID**: `paperless`
    - **Provider Settings**: Auto-signup is enabled (`PAPERLESS_SOCIALACCOUNT_AUTO_SIGNUP = "true"`), and email
      verification is bypassed.
- **Trusted Proxies**: Configured to trust Caddy headers from the Tailscale subnet (
  `PAPERLESS_TRUSTED_PROXIES = "100.64.0.0/10"`).

## Version and Upgrades

The running version is the `/opt/paperless` tree on `proxmox-applications-debian`
(a symlink to the unpacked release, `/opt/paperless-ngx`). The playbook does not install
that tree; it only builds the thin runtime image (`roles/apps/files/paperless/Containerfile`)
whose tag, `localhost/fleet-paperless:<version>`, names the tree it expects. A new tag makes
`build-paperless.yml` rebuild the image with current Debian packages.

Current target: **3.5.1**. Upgrade order (manual, on the guest, as root). Steps 3 and 5
run in the image that is already installed (`localhost/fleet-paperless:3.1.3`), which has
the same `python3`:

1. Stop the four `paperless-*` units and take a Postgres dump of the `paperless` database.
2. Unpack `paperless-ngx-v3.5.1.tar.xz` (release asset, sha256
   `51fcc4e9ca436c46b3253fa84e90a5392625213ce09ce301cbcded679f2009cb`) with
   `--strip-components=1` into a fresh directory such as `/opt/paperless-ngx-3.5.1`. Do not
   unpack over the old tree: stale migrations break `manage.py migrate`.
3. Build `.venv` in the new tree from its `requirements.txt`, inside the image with the new
   tree mounted read-write, so the venv matches the container's interpreter.
4. Point `/opt/paperless-ngx` (and so `/opt/paperless`) at the new tree. Keep the old tree
   until the soak is done.
5. In the image, as uid 315 from `/opt/paperless/src` with `/etc/paperless.env`:
   `python3 manage.py migrate`, then `python3 manage.py document_index reindex --if-needed`
   and `python3 manage.py document_llmindex migrate` (both no-ops when current).
6. Run the playbook for the guest. It builds `localhost/fleet-paperless:3.5.1`, adds
   `PAPERLESS_ALLOWED_HOSTS` to the env file and starts the units.
7. Check `https://paperless.alexmayers.co.za/accounts/login/` and the Caddy upstream health.

Before step 5, rolling back is repointing the symlink. After it, the Postgres dump is
needed as well as the old tree.
