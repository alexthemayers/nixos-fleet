# Proxmox host (`proxmox`, 192.168.3.100)

Debian/PVE, managed by `ansible/proxmox.yml` (`make proxmox-host-check`, then
`make deploy-proxmox-host`). Needs `ansible/.vault_pass.txt` (Keycloak
OpenID client key in `group_vars/all/vault.yml`).

- **Hardware:** Gigabyte B860I (BIOS F10), Core Ultra 5 225 (6P+4E), 94 GiB,
  one 238 GiB NVMe (`pve` VG: root 69G, `local-lvm` thin pool 141G with only
  VM 100's 32G disk). X710: `vmbr0` (MTU 9000) on port 1, 16 SR-IOV VFs on
  port 2. The iGPU (`00:02.0`, `xe`) is the host's, used by the container.
- **Guests:** 100 `truenas-scale` (all four data disks passed through; root on
  `local-lvm`; starts first). 110 is the GitLab guest, root on NFS
  (`truenas-storage`). Everything else runs in the NixOS
  [proxmox container](proxmox-container.md), which waits for TrueNAS NFS
  (`wait-truenas.service`).
- **Firewall:** `fleet_host` nftables table: inbound only on `tailscale0`, LAN
  SSH and 8006, and Tailscale's UDP 41639.
- **Admin login:** Keycloak user `alex.mayers@Keycloak` (`pve_config`, which
  overwrites `/etc/pve/*.cfg`: never change users or storage in the UI only).
- **Monitoring:** node, systemd and smartctl exporters, Vector to Loki,
  `hardware-telemetry.timer` (iGPU driver, SR-IOV, MCE/AER, ACPI BERT), `intel-gpu-telemetry.timer` and
  `truenas-zpool-metrics.timer` (pool health via `qm guest exec 100`). Alerts:
  Grafana `fleet-hardware`.

Gotchas:
- Network changes are written, not applied: review, then `ifreload -a`.
  Kernel and modprobe changes need a reboot.
- `node_reboot_required` never fires: PVE kernels don't write the flag file.
- DKMS (`r8125`) must build before a reboot
  ([updates.md](../runbooks/updates.md)).
- Hard resets: [proxmox-hardware-crash.md](../runbooks/proxmox-hardware-crash.md).
