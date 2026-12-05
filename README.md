# nixos-fleet

Config for a homelab: one Proxmox box at home plus two small cloud VMs.

| Host | What | Managed by |
|---|---|---|
| `proxmox` | Debian/PVE host; runs TrueNAS (VM 100) and four Debian guests | `ansible/` |
| `proxmox-*-debian`, `proxmox-dev` | apps, GitLab, observability, builder | `collections/ansible_collections/fleet/debian_guest` |
| `xcloud-caddy` | public edge (Caddy, WAF, oauth2-proxy) | this flake |
| `xcloud-postgres` | Postgres, PgBouncer, Redis | this flake |
| `gaming` | desktop | this flake |

The Debian guests are moving into a NixOS container on the Proxmox host, and
the host will later become bare-metal NixOS.

- Rules for agents (and humans): [AGENTS.md](AGENTS.md)
- How to deploy: [docs/deployments.md](docs/deployments.md)
- Why things are the way they are: [docs/decisions.md](docs/decisions.md)
- Services: [docs/services/](docs/services/); runbooks: [docs/runbooks/](docs/runbooks/)

```bash
make ci                          # fmt check, flake check, ansible-lint, shellcheck
make deploy-host HOST=<host>     # on proxmox-dev, see docs/deployments.md
make edit-secrets HOST=<dir>     # sops
```
