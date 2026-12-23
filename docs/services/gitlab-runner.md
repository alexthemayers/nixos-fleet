# GitLab runner

CI for every project, in the [proxmox container](proxmox-container.md).
Module: `services/gitlab-runner.nix`. The bazzite desktop's project runner
(id 3) takes jobs too while it is awake.

- One job at a time, Docker executor against rootless Podman: `podman-ci`
  serves the Docker API as user `gitlab-runner` (uid 2001, subuids
  365536-431071) on `/run/user/2001/podman/podman.sock`. Jobs run in the
  `podman-ci` cgroup (`MemoryMax` 12.5G): crun can't give each its own.
- Instance runner id 5 (Admin area; untagged, every project, 1 h timeout).
  Token and URL: sops `gitlab-runner/env`. To replace it: put a new instance
  runner's token there, delete `/var/lib/gitlab-runner/.gitlab-runner/config.toml`,
  restart `gitlab-runner`. Job caches: `/var/lib/gitlab-runner-cache`
  (`ssd/gitlab-runner-cache`, not snapshotted, safe to empty).
- Job images come through the [registry cache](registry-cache.md).
- GitLab is `http://gitlab.ci.internal:8080`: loopback for the runner,
  `169.254.1.2` (pasta's way back here) in jobs, whose helper uploads
  artifacts. Jobs clone over the public URL. Otherwise jobs reach the internet
  only (`roles/firewall`; blocked: `journalctl -k -g ci-egress-drop` on the host). State, disposable:
  `/var/lib/gitlab-runner` (`ssd/gitlab-runner`, 100G quota, no snapshots;
  images pruned weekly). Metrics: `127.0.0.1:9252`, job `gitlab-runner`.

Gotchas (nspawn, as for Hermes):
- A rootless container can't mount its own `/proc` here: CI containers share
  the container's PID namespace (`pidns = "host"` in the CI-only
  containers.conf). Jobs can see the container's process list.
- No keyring, no default sysctls; cgroupfs, since `podman-ci` has no user
  D-Bus. All containers get `pasta` from `netns`: the bridge needs netavark
  to set `ip_forward`, and `/proc/sys` is read-only. Don't set the runner's
  `network_mode`: it then attaches jobs to that network, bridge-only.
- Changing `registrationFlags` re-registers and unregisters the old entry:
  stop `gitlab-runner` and delete its `config.toml` first, as above.
