# Deployments

CI (`make ci`) only lints. The operator deploys by hand.

## NixOS hosts (`xcloud-caddy`, `xcloud-postgres`, `gaming`)

Build on `proxmox-dev`, never on the laptop or `gaming`. deploy-rs copies the
closure and switches; hosts substitute only from `cache.nixos.org`.

```bash
rsync -az --delete --exclude='.git/' --exclude='result' --exclude='.direnv/' \
  /Users/alex/code/nixos-fleet/ root@proxmox-dev:/root/nixos-fleet-deploy/
ssh -A root@proxmox-dev 'cd /root/nixos-fleet-deploy && make deploy-host HOST=<host>'
```

- `ssh -A` is required: proxmox-dev has no deploy key of its own.
- The rsync copy has no `.git`, so it sees untracked files; a checkout eval
  does not (`git add` first).
- Rollback: [runbooks/rollback.md](runbooks/rollback.md).

## Ansible

| Target | Command |
|---|---|
| Proxmox host | `make proxmox-host-check`, then `make deploy-proxmox-host` |
| Debian guests | `make debian-<guest>-check`, then `make deploy-debian-<guest>` (`guest`, `gitlab`, `observability`, `dev`) |

Extra flags: `ANSIBLE_ARGS="--tags jellyfin"`. Update windows:
[runbooks/updates.md](runbooks/updates.md).
