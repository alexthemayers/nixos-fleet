# nixos-fleet

Config for a homelab: one Proxmox box at home plus a small cloud VM.

| Host | What | Managed by |
|---|---|---|
| `proxmox` | Debian host (Proxmox kernel and ZFS); the ZFS pools | `ansible/` |
| `proxmox` container | every app incl. GitLab, observability, backups (NixOS, systemd-nspawn) | this flake (`hosts/proxmox`) |
| `xcloud-caddy` | public edge (Caddy, oauth2-proxy and its Redis) | this flake |

The Proxmox host may later become bare-metal NixOS. The gaming PC has its own repo, `nix/gaming`.

- Rules for agents (and humans): [AGENTS.md](AGENTS.md)
- How to deploy: [docs/deployments.md](docs/deployments.md)
- Why things are the way they are: [docs/decisions.md](docs/decisions.md)
- Services: [docs/services/](docs/services/); runbooks: [docs/runbooks/](docs/runbooks/)

```bash
make ci                          # fmt check, flake check, ansible-lint, shellcheck
make deploy-host HOST=<host>     # on root@proxmox, see docs/deployments.md
make edit-secrets HOST=<dir>     # sops
```
