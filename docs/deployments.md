# Deployments

CI (`make ci`) only lints. The operator deploys by hand. Every x86 build runs
on the Proxmox host, never on the laptop or `gaming`; hosts substitute only
from `cache.nixos.org`.

```bash
rsync -az --delete --exclude='.git' --exclude='result' --exclude='.direnv/' \
  /Users/alex/code/nixos-fleet/ root@proxmox:/root/nixos-fleet-deploy/
ssh -A root@proxmox 'cd /root/nixos-fleet-deploy && make deploy-container'
ssh -A root@proxmox 'cd /root/nixos-fleet-deploy && make deploy-host HOST=<host>'
```

- `deploy-container`: the NixOS container on the host
  ([proxmox-container.md](services/proxmox-container.md)).
- `deploy-host`: `xcloud-caddy`, `gaming` via deploy-rs.
  `ssh -A` is required: the host has no deploy key of its own.
- The rsync copy has no `.git`, so it sees untracked files; a checkout eval
  does not (`git add` first).
- Order: container, then `xcloud-caddy`: the edge dials the container's
  compressing Caddy, which must already listen.
- Rollback: [runbooks/rollback.md](runbooks/rollback.md).

## Ansible

| Target | Command |
|---|---|
| Proxmox host | `make proxmox-host-check`, then `make deploy-proxmox-host` |

Extra flags: `ANSIBLE_ARGS="--tags zfs"`. Update windows:
[runbooks/updates.md](runbooks/updates.md).
