# Proxmox host playbook

Configures the host `proxmox` (192.168.3.100): Debian with Proxmox's kernel
and ZFS; the rest of PVE is removed.

| Role | Does |
|---|---|
| `system` | hostname, hosts, locale, SSH, postfix, chrony |
| `apt_repos` | Debian, Proxmox (kernel, ZFS), Vector, Tailscale (keys sha256-pinned) |
| `packages` | admin tools, DKMS deps, `r8125-dkms`, iperf3, node exporter |
| `kernel` | GRUB cmdline, modules, modprobe |
| `networking` | `vmbr0`, Realtek NIC disabled |
| `nixos_container` | Nix, state LV, ZFS binds, the NixOS container `proxmox` |
| `firewall` | default-drop inbound: tailnet and LAN SSH |
| `monitoring`, `systemd_exporter`, `smartctl_exporter`, `vector` | metrics and logs |
| `tailscale`, `dbus` | tailnet on port 41639; D-Bus limits |

Needs an SSH alias `proxmox`.

```bash
make proxmox-host-check                 # dry run
make deploy-proxmox-host                # apply
cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml --tags <role>
```

Never use `--tags packages` for a small change: it also runs the full
dist-upgrade. Upgrades go through `make updates-proxmox`
([updates.md](../docs/runbooks/updates.md)).
