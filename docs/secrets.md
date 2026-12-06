# Secrets

Everything secret is sops-encrypted in `secrets/<name>/secrets.yaml`.
Recipients per directory are in `.sops.yaml`.

| Directory | Recipients | Decrypted by |
|---|---|---|
| NixOS hosts (`xcloud-*`, `gaming`) | alex + host age key | sops-nix on the host, into `/run/secrets` |
| `proxmox` (the container) | alex + the container's SSH host key as age (`ssh-to-age`) | sops-nix in the container |
| `proxmox-gitlab-debian` | alex only | the Ansible controller at play time |
| `proxmox-host` | alex only | nobody automatically: the backup copy of the `hdd`/`ssd` pool keys. Restore: write each to `/etc/zfs/keys/<pool>.key` (0400) |
| `router` | alex + the container's SSH host key (ssh-ed25519) | `scripts/router-reboot.py` in the container |

- Edit: `make edit-secrets HOST=<dir>`. After changing recipients:
  `make updatekeys`.
- Never put a secret in a Nix attribute: the store is world-readable. Inject
  it at run time with a `sops.templates` `EnvironmentFile`, an app's
  read-from-file option (Grafana `$__file{}`), or GitLab's ERB `File.read`.
- The Proxmox host's Ansible vault password lives only in
  `ansible/.vault_pass.txt` on the operator machine.
