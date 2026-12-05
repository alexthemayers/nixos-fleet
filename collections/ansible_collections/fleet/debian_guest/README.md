# fleet.debian_guest

Builds and maintains the GitLab guest (VM 110). Goes away when GitLab moves
into the NixOS container on the Proxmox host (once nixpkgs has its version).
Guest doc: `docs/services/proxmox-gitlab-debian.md`.

| Role | Does |
|---|---|
| `vm` | creates the VM on `proxmox` (raw disk on `truenas-storage`, X710 VF) |
| `base`, `network`, `firewall`, `tailscale`, `monitoring` | OS, iavf NIC, nftables, tailnet, exporters + Vector |
| `gitlab`, `registry_cache` | Omnibus GitLab (held), backups, pull-through caches |

`make debian-gitlab-check`, then `make deploy-debian-gitlab`. Extra flags go
in `ANSIBLE_ARGS`. Guest SSH goes through `ProxyJump proxmox`.
