# Registry cache (`services/registry-cache.nix`, proxmox container)

Pull-through caches so CI doesn't hit pull limits (Docker Hub: 100 an hour for
the whole house). Tailnet only, plain HTTP, public images only: no upstream logins.

| Cache | Port | For |
|---|---|---|
| `registry-cache-docker` | 5010 | `docker.io`, `mirror.gcr.io` |
| `registry-cache-ghcr` | 5011 | `ghcr.io` |
| `registry-cache-quay` | 5012 | `quay.io` |
| `registry-cache-gcr` | 5013 | `gcr.io` |

- Image names stay as they are: Podman tries the cache, then the real registry.
  With a cache down CI still works, without its protection. A **full** one fails jobs.
- Tags are checked upstream on each pull; if that fails the cached one is served.
  Images are dropped after 7 days and fetched again.
- Data: host `ssd/registry-cache` (100G quota, no snapshots). Safe to empty with the units stopped.
- Alerts: `RegistryCache*`, plus the general ones. Dashboard: GitLab, "CI image caches".
- The [proxmox runner](gitlab-runner.md) is set up here, for the images of its
  jobs. A `podman build` inside its jobs still goes straight out.
- **bazzite** isn't managed here. By hand: a `registries.conf.d` file with one block per registry:
  ```toml
  [[registry]]
  location = "docker.io"
  [[registry.mirror]]
  location = "proxmox.bee-phrygian.ts.net:5010"
  insecure = true
  ```
  Mount it into jobs as well (`volumes` in the runner's `config.toml`): most
  pulls are rustfin's `podman build`, inside the job.
