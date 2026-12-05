# Secrets

Everything secret is sops-encrypted in `secrets/<name>/secrets.yaml`.
Recipients per directory are in `.sops.yaml`.

| Directory | Recipients | Decrypted by |
|---|---|---|
| NixOS hosts (`xcloud-*`, `gaming`) | alex + host age key | sops-nix on the host, into `/run/secrets` |
| Debian guests (`proxmox-*-debian`) | alex only | the Ansible controller at play time |
| `proxmox-dev` | alex (+ the retired NixOS VM's age key) | the Ansible controller |
| `router` | alex + proxmox-dev SSH host key | `scripts/router-reboot.py` on proxmox-dev |

- Edit: `make edit-secrets HOST=<dir>`. After changing recipients:
  `make updatekeys`.
- Never put a secret in a Nix attribute: the store is world-readable. Inject
  it at run time with a `sops.templates` `EnvironmentFile`, an app's
  read-from-file option (Grafana `$__file{}`), or GitLab's ERB `File.read`.
- The Proxmox host's Ansible vault password lives only in
  `ansible/.vault_pass.txt` on the operator machine.
