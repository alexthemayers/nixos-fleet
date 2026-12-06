# Proxmox host playbook

Configures the Proxmox VE host `proxmox` (192.168.3.100). The Debian guests
are a separate collection (`collections/ansible_collections/fleet/debian_guest`).

| Role | Does |
|---|---|
| `system` | hostname, hosts, locale, SSH, legacy iptables, postfix, chrony |
| `apt_repos` | Debian, PVE no-sub, Vector, Tailscale (keys sha256-pinned) |
| `packages` | admin tools, DKMS deps, `r8125-dkms`, iperf3, node exporter |
| `pve_config` | overwrites `/etc/pve/{datacenter,storage,user,domains}.cfg`, PCI maps |
| `kernel` | GRUB cmdline, modules, modprobe |
| `networking` | `vmbr0`, SR-IOV parent, Realtek NIC disabled |
| `sriov` | 16 X710 VFs (one goes to the GitLab guest) |
| `nixos_container` | Nix, state LV, NFS mounts, the NixOS container `proxmox` |
| `firewall` | default-drop inbound: tailnet, LAN SSH and web UI |
| `monitoring`, `systemd_exporter`, `smartctl_exporter`, `vector` | metrics and logs |
| `tailscale`, `dbus`, `pve_nag` | tailnet on port 41639; D-Bus limits; no subscription nag |

Needs `ansible/.vault_pass.txt` (from the operator; never commit it) and an
SSH alias `proxmox`.

```bash
make proxmox-host-check                 # dry run
make deploy-proxmox-host                # apply
cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml --tags <role>
```

Never use `--tags packages` for a small change: it also runs the full
dist-upgrade. Upgrades go through `make updates-proxmox`
([updates.md](../docs/runbooks/updates.md)).
