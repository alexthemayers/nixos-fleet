# Container Registry Service Configuration

This document describes the deployment and configuration details of the **Container Registry** service in the
`nixos-fleet` infrastructure.

## Overview

The container registry system acts as a pull-through cache for remote container images and provides storage for GitLab's
container registry. It runs on **`proxmox-gitlab-debian`**. The NixOS disk was destroyed on 2026-11-04.
Runner mirrors in this tree point at `proxmox-gitlab-debian:5000`–`:5003` and take effect when `proxmox-dev` is
deployed.

## Networking and Ports

Local registry cache containers expose the following ports:

- `5000` (TCP) &rarr; Docker Hub Registry Cache
- `5001` (TCP) &rarr; GHCR Registry Cache
- `5002` (TCP) &rarr; Quay Registry Cache
- `5003` (TCP) &rarr; GCR Registry Cache
- `5005` (TCP) &rarr; GitLab Container Registry (reverse proxied via Caddy as
  `registry.alexmayers.co.za`). The edge vhost disables Coraza and the shared
  `:443` `read_body` timeout is `1h`
  ([caddy.md](caddy.md)). Token realm and the verification certificate are
  in [gitlab.md](gitlab.md).

## Storage and Mounts

To handle heavy registry IO without impacting SSD lifecycle or saturating the host's filesystem, a loopback NFS
attachment is configured:

- **Build Cache Attachment**: `services.build-cache.attachments.container-registry` mounts the NFS share
  `truenas-scale:/mnt/ssd/container-registry` to `/mnt/nfs/container-registry`.
- **Loopback Mount**: A sparse image file `container-registry.img` (50G size) is created on the NFS share and mounted
  locally to `/mnt/ssd/container-registry` formatted as `ext4`.
- **Registry Folders**: Subdirectories are structured as follows:
    - `/mnt/ssd/container-registry/cache/docker`, `/ghcr`, `/quay`, `/gcr` (used by Podman cache containers).
    - `/mnt/ssd/container-registry/gitlab` (bind-mounted to `/var/lib/gitlab/shared/registry` for GitLab's registry
      storage).

## Key Configurations

- **Rootless Podman Cache Containers**: Caches are deployed using rootless Podman containers run as the system user
  `docker-registry` (UID 994, GID 980). The `registry_cache` role pins the sub-uid/gid range
  (`docker-registry:500000:65536` in `/etc/subuid` and `/etc/subgid`) that isolates container operations.
- **Cache data ownership**: everything under `/mnt/ssd/container-registry/cache/*` is `994:980`, mode `0770`. The
  role re-asserts owner and group recursively on every apply, because the group was renumbered to 980 after blobs
  existed and 532 docker-cache entries kept the old GID 993 (now `clock`) until 2026-11-08. Check:
  `find /mnt/ssd/container-registry/cache \( ! -user 994 -o ! -group 980 \)` must print nothing. Entries under
  `/var/lib/docker-registry-cache/*/.local` are rootless Podman layer files mapped through the sub-uid range and
  are expected to carry other owners.
- **Weekly Garbage Collection**: A oneshot systemd service (`container-registry-gc`) runs at Sunday 04:00:00 to clean up
  untagged cached layers across all registries using:
  ```bash
  podman exec <container> bin/registry garbage-collect /etc/docker/registry/config.yml --delete-untagged
  ```
  Two things it must get right, both learned from a GC that failed every week
  in `state=failed` (`ServiceDown`):
  - Rootless Podman maps the `docker-registry` sub-uid/gid range with the
    setuid `newuidmap`/`newgidmap` wrappers in `/run/wrappers/bin`. A unit
    `path` replaces `PATH` entirely, dropping that directory, so the GC unit
    adds `builtins.dirOf config.security.wrapperDir` back or Podman exits with
    `newuidmap ... not found in $PATH`. The `podman-*-registry-cache` units
    carry the same `path`, so a reboot would break them too.
  - Each cache runs under its own `HOME`
    (`/var/lib/docker-registry-cache/<name>`) and `XDG_RUNTIME_DIR`
    (`/run/<name>`). `podman exec` only finds the running container when
    pointed at that same store and runroot, so the GC sets both per cache
    rather than using one shared context (which sees an empty store:
    `no such container`).
  - A cache nothing has pulled through yet has no
    `/docker/registry/v2/repositories`, and `registry garbage-collect` exits
    non-zero with `Path not found`. The GC treats that one message as an empty
    cache and skips it, so an unused mirror does not fail the whole unit.
- **Registry Mirrors**: Host nodes route their container runtime pull requests to these local caches by overriding
  `/etc/containers/registries.conf` (e.g. mapping `docker.io` requests to `proxmox-gitlab-debian:5000`).
