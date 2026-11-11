# GitLab Runner Service Configuration

This document describes the deployment and configuration details of the
**GitLab Runner** service in the `nixos-fleet` infrastructure.

## Overview

The GitLab Runner runs CI jobs. It runs on **`proxmox-dev-debian`**, which
answers on the tailnet as `proxmox-dev`. See
[proxmox-dev-debian.md](proxmox-dev-debian.md).

CI is lint/fmt/inventory/ansible-lint only. It does not build host
toplevels or deploy
([adr/2026-11-05-ci-lint-only.md](../adr/2026-11-05-ci-lint-only.md)).

## Networking and Ports

- **Metrics Interface**: Exposes Prometheus metrics on `[::]:9252`.
- **Backend Communications**: Connects outwards to GitLab via
  `https://gitlab.alexmayers.co.za`.

## Secrets Management

- **`gitlab/runner_token`**: Decrypted by SOPS and written to an
  environment file (`gitlab-runner-env`) to authorize the runner with
  GitLab.

## Storage and Rootless Podman Execution

To isolate build environments and keep them secure, the runner uses
**rootless Podman**:

1. **User Scope**: Runs as system user `gitlab-runner`. Sub-uid/gid
   mappings are defined to enable rootless networking and filesystem
   operations.
2. **Podman socket**: `gitlab-runner-podman.service` runs `podman system
   service` as `gitlab-runner` on
   `unix:///run/gitlab-runner/podman.sock`. `XDG_RUNTIME_DIR` is
   `/run/user/<uid>`, created before start. Pasta's AppArmor profile
   allows its netns and pid files only on that path. The socket
   directory is a systemd `RuntimeDirectory` and does not hold them. A
   cache volume starts a permission container on this network; that
   container fails when the runtime directory is `/run/gitlab-runner`.
3. **Execution Configuration**: The runner is registered with the
   `docker` executor, passing `--docker-host` pointing to the private
   rootless Podman socket. GitLab jobs use `nixos/nix:2.35.6` (Nix
   preinstalled; `.#ci-tools` for bash/make/openssh/python3/gawk/ansible/
   ansible-lint). The tag and `pull_policy: [if-not-present, always]`
   live in this repo's `.gitlab-ci.yml`, not in the shared runner
   config. The helper image stays on the runner default (`always`). See
   [adr/2026-11-11-ci-image-pull-if-present.md](../adr/2026-11-11-ci-image-pull-if-present.md)
   and
   [adr/2026-11-05-ci-lint-only.md](../adr/2026-11-05-ci-lint-only.md).
   ```toml
   [[runners]]
     executor = "docker"
     [runners.docker]
       host = "unix:///run/gitlab-runner/podman.sock"
   ```
4. **State storage**: the runner keeps its state on the local VM disk at
   `/var/lib/gitlab-runner`. There is no NFS loop image on
   `proxmox-dev`. Registry caches live on `proxmox-gitlab-debian` (see
   [container-registry.md](container-registry.md)). Runner disk usage is
   bounded by the VM disk, which is worth watching if job artifacts grow.
5. **No privileged containers**: `--docker-privileged` is deliberately
   off so a CI job cannot read the operator age key on this host.

## Key Configurations

- **Allowed pull policies**: `patch-runner-config.py` adds
  `allowed_pull_policies = ["always", "if-not-present"]` when the key
  is missing. It does not set `pull_policy`. Jobs that name no policy
  still pull `always`. This repo asks for `[if-not-present, always]`
  ([adr/2026-11-11-ci-image-pull-if-present.md](../adr/2026-11-11-ci-image-pull-if-present.md)).
- **Registry Mirrors Integration**: Overwrites
  `/etc/containers/registries.conf` for Podman runtimes to force the
  runner to pull image layers from the local caches (e.g.
  `proxmox-gitlab-debian:5000` for Docker Hub) rather than downloading
  them over the WAN on every job run.
- **Concurrency**: Set to a maximum of `10` concurrent jobs; the docker
  executor `limit` is 4. The `test` job also takes
  `resource_group: proxmox-dev-nix` so a flake check does not overlap
  other Nix work on the 12 GiB VM.
- **Config directory mode**: the `builder` role keeps `/etc/gitlab-runner` at
  `0750 root:gitlab-runner` and `config.toml` at `0640`. A `gitlab-runner`
  package upgrade resets the directory to `0700` (seen 2026-11-08 after
  19.5.3); the runner itself runs as root, so nothing breaks, but the drift is
  real. `make deploy-debian-dev ANSIBLE_ARGS='--tags builder'` restores it and
  restarts nothing.
- **DynamicUser Disabled**: Dynamic system users are disabled on the
  systemd service to prevent group and file permission conflicts when
  interacting with the socket.

## Alerting

Rules live in the `gitlab-runner` group in
[`roles/observability/files/rules.yaml`](../../collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml). User job
failures (`gitlab_runner_failed_jobs_total`) are not paged.
Dashboard: `fleet-gitlab`.

| Alert | Catches |
|---|---|
| `GitLabRunnerErrors` | `level=~"error|fatal|panic"` |
| `GitLabRunnerHealthCheckFailing` | worker health-check failures |
| `GitLabRunnerConfigLoadFailed` | config reload errors |
