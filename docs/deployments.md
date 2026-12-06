# Deployments

CI (`make ci`) only lints. The operator deploys by hand. Every x86 build runs
on the Proxmox host, never on the laptop or `gaming`; hosts substitute only
from `cache.nixos.org`.

```bash
rsync -az --delete --exclude='.git/' --exclude='result' --exclude='.direnv/' \
  /Users/alex/code/nixos-fleet/ root@proxmox:/root/nixos-fleet-deploy/
ssh -A root@proxmox 'cd /root/nixos-fleet-deploy && make deploy-container'
ssh -A root@proxmox 'cd /root/nixos-fleet-deploy && make deploy-host HOST=<host>'
```

- `deploy-container`: the NixOS container on the host
  ([proxmox-container.md](services/proxmox-container.md)).
- `deploy-host`: `xcloud-caddy`, `xcloud-postgres`, `gaming` via deploy-rs.
  `ssh -A` is required: the host has no deploy key of its own.
- The rsync copy has no `.git`, so it sees untracked files; a checkout eval
  does not (`git add` first).
- Rollback: [runbooks/rollback.md](runbooks/rollback.md).
- TrueNAS → host pools cutover and its rollback (one-off):
  [runbooks/retire-truenas.md](runbooks/retire-truenas.md).

## Ansible

| Target | Command |
|---|---|
| Proxmox host | `make proxmox-host-check`, then `make deploy-proxmox-host` |
| GitLab guest (VM 110) | `make debian-gitlab-check`, then `make deploy-debian-gitlab` |

Extra flags: `ANSIBLE_ARGS="--tags gitlab"`. Update windows:
[runbooks/updates.md](runbooks/updates.md).
