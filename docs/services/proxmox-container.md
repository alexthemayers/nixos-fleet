# The `proxmox` container

A NixOS systemd-nspawn container on the Proxmox host, sharing its network,
Nix store and tailnet name. Config: `hosts/proxmox/` plus every
`fleet/apps/*.nix` with `host = "proxmox"`. Host side:
`ansible/roles/nixos_container`.

| What | Where |
|---|---|
| Root and all app state | LV `pve/container-proxmox` (120G) at `/var/lib/machines/proxmox` |
| Nightly copy of `/var/lib` | TrueNAS `ssd/proxmox-state` (03:00 rsync, 14 daily snapshots) |
| Bulk data | NFS from TrueNAS over the LAN: `/mnt/nfs/media`, `/mnt/nfs/immich/*`, `/mnt/nfs/backup-relay` |
| System generations | `/nix/var/nix/profiles/per-container/proxmox` on the host |

- **Deploy:** on `root@proxmox`, `make deploy-container`. Roll back with
  `scripts/deploy-container.sh rollback`.
- **Shell:** `machinectl shell proxmox` on the host, or `ssh -p 2222 root@proxmox`.
- **Restore an app:** stop its unit, copy its directory back from
  `/mnt/nfs/proxmox-state/var-lib/` (or a `.zfs/snapshot` on TrueNAS), start it.

Gotchas:
- Every TrueNAS export maps all clients to root: file owners on NFS mean
  nothing, and no app needs a fixed uid.
- The container can't set sysctls or a firewall. Those are the host's
  (`roles/nixos_container`, `roles/firewall`).
- Jellyfin, the arr apps, Immich and rustfin store absolute paths. NFS mount
  paths match the old guests; Jellyfin binds its state at the old `/config`.
- Logs go to the host journal (`journalctl -M proxmox`); the host's Vector
  ships them.
