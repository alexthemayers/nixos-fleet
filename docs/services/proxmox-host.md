# Proxmox host (`proxmox`, 192.168.3.100)

Debian/PVE, managed by `ansible/proxmox.yml` (`make proxmox-host-check`, then
`make deploy-proxmox-host`). Needs `ansible/.vault_pass.txt` (Keycloak
OpenID client key in `group_vars/all/vault.yml`).

- **Hardware:** Gigabyte B860I (BIOS F10), Core Ultra 5 225, 94 GiB, one
  238 GiB NVMe (`pve` VG: root 69G, `local-lvm` 141G). X710: `vmbr0` (MTU
  9000) on port 1, with its 16 SR-IOV VFs (VF ↔ host stays in the card); port 2 unused. The iGPU (`xe`) is the container's.
- **Pools** (`roles/zfs`, TrueNAS's until 2026-12) under `/mnt`: `hdd` (2× 26 TB
  mirror: media, photos, documents), `ssd` (2× 1 TB mirror: VM 110's disk,
  GitLab, backups, container state). Sanoid snapshots every dataset
  daily (7 kept); Debian's cron scrubs monthly. Alerts: `ZfsPool*`.
- **Guests:** VM 110 (GitLab): root on `ssd-images`, its GitLab and registry
  images over NFS from this host. Everything else is the
  [proxmox container](proxmox-container.md).
- **Firewall:** `fleet_host` nftables: inbound only on `tailscale0`, LAN SSH
  and 8006, NFS from VM 110, and Tailscale's UDP 41639.
- **Admin login:** Keycloak user `alex.mayers@Keycloak` (`pve_config`
  overwrites `/etc/pve/*.cfg`: never change users or storage in the UI only).
- **Monitoring:** node/systemd/smartctl exporters, Vector, hardware timers.

Gotchas:
- Network changes are written, not applied: review, then `ifreload -a`.
  Kernel and modprobe changes need a reboot.
- `node_reboot_required` never fires: PVE kernels don't write the flag file.
- DKMS (`r8125`) must build before a reboot ([updates.md](../runbooks/updates.md));
  hard resets: [proxmox-hardware-crash.md](../runbooks/proxmox-hardware-crash.md).
- Until VM 100 (old TrueNAS) is destroyed: never give it the disks while the
  host has the pools; no `zpool upgrade` ([retire-truenas.md](../runbooks/retire-truenas.md)).
