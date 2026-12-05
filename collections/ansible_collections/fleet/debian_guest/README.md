# fleet.debian_guest

Builds and maintains the four Debian guests (VMs 109–112). Goes away when the
apps move into the NixOS container on the Proxmox host. Guest docs:
`docs/services/proxmox-*-debian.md`.

| Role | Runs on | Does |
|---|---|---|
| `vm` | `proxmox` | creates the VM (raw disk on `truenas-storage`, X710 VF, iGPU if asked) |
| `base`, `network`, `firewall`, `nfs`, `tailscale`, `monitoring` | every guest | OS, iavf NIC, nftables, NFS mounts, tailnet, exporters + Vector |
| `apps` | 109 | rootless Podman units, one tag per app |
| `gitlab`, `registry_cache` | 110 | Omnibus GitLab (held), backups, pull-through caches |
| `observability` | 111 | Prometheus, Loki, Grafana, Alertmanager, ntfy |
| `builder` | 112 | Nix builder, backup-relay |

`site.yml` refuses to run without `--limit`; the make targets set it:
`make debian-{guest,gitlab,observability,dev}-check`, then
`make deploy-debian-{guest,gitlab,observability,dev}`. Extra flags go in
`ANSIBLE_ARGS`. Guest SSH goes through `ProxyJump proxmox`.
