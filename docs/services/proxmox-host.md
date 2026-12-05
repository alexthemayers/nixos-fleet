# Proxmox host (`proxmox`, 192.168.3.100)

Debian/PVE, managed by `ansible/proxmox.yml` (`make proxmox-host-check`, then
`make deploy-proxmox-host`). Needs `ansible/.vault_pass.txt` (Keycloak
OpenID client key in `group_vars/all/vault.yml`).

- **Hardware:** Gigabyte B860I (BIOS F10), Core Ultra 5 225 (6P+4E), 94 GiB,
  one 238 GiB NVMe (`pve` VG: root 69G, `local-lvm` thin pool 141G with only
  VM 100's 32G disk). X710: `vmbr0` (MTU 9000) on port 1, 16 SR-IOV VFs on
  port 2. iGPU `00:02.0` is bound to `vfio-pci` for VM 109.
- **Guests:** 100 `truenas-scale` (all four data disks passed through; root on
  `local-lvm`; starts first, 90 s delay). 109–112 are Debian guests from
  `fleet.debian_guest`, with raw roots on NFS
  `192.168.3.9:/mnt/ssd/proxmox/storage-pool` (`truenas-storage`), so they
  cannot start until TrueNAS serves NFS.
- **Admin login:** Keycloak user `alex.mayers@Keycloak`, granted in
  `ansible/roles/pve_config/templates/user.cfg.j2`. `pve_config` overwrites
  `/etc/pve/*.cfg`, so never change users or storage in the UI only.
- **Monitoring:** node, systemd and smartctl exporters, Vector to Loki,
  `hardware-telemetry.timer` (VFIO, SR-IOV, MCE/AER, ACPI BERT) and
  `truenas-zpool-metrics.timer` (pool health via `qm guest exec 100`). Alerts:
  Grafana `fleet-hardware`.

Gotchas:
- Network changes are written, not applied: review, then `ifreload -a`.
  Kernel and modprobe changes need a reboot.
- `node_reboot_required` never fires: PVE kernels don't write the flag file.
- `i915-sriov-dkms` is installed but unused and can fail to build; DKMS must
  pass before a reboot ([updates.md](../runbooks/updates.md)).
- Hard resets: [proxmox-hardware-crash.md](../runbooks/proxmox-hardware-crash.md).
