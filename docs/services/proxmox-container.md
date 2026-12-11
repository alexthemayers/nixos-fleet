# The `proxmox` container

A NixOS systemd-nspawn container on the Proxmox host, sharing its network,
Nix store and tailnet name. Config: `hosts/proxmox/` plus every
`fleet/apps/*.nix` with `host = "proxmox"`. Host side:
`ansible/roles/nixos_container`.

| What | Where |
|---|---|
| Root and all app state | LV `pve/container-proxmox` (120G) at `/var/lib/machines/proxmox` |
| Nightly copy of `/var/lib` | `ssd/proxmox-state` (03:30 rsync, not Prometheus, Loki or the binds; 7 daily snapshots by the host's sanoid) |
| Bulk data | Host ZFS datasets bound in (`container_binds`): `/mnt/nfs/media`, `/mnt/nfs/immich/*`, `/mnt/nfs/tdarr-cache`, `/mnt/nfs/backup-relay`, `/var/lib/postgresql` ([postgres.md](postgres.md)) |
| System generations | `/nix/var/nix/profiles/per-container/proxmox` on the host |

- **Deploy:** on `root@proxmox`, `make deploy-container`. Roll back with
  `scripts/deploy-container.sh rollback`.
- **Shell:** `machinectl shell proxmox` on the host, or `ssh -p 2222 root@proxmox`.
- **Restore an app:** stop its unit, copy its directory back from
  `/mnt/nfs/proxmox-state/var-lib/` (or `/mnt/ssd/proxmox-state/.zfs/snapshot` on the host), start it.

Gotchas:
- Owners on the datasets are real: the library is group `media` (setgid dirs).
- The container can't set sysctls or a firewall. Those are the host's
  (`roles/nixos_container`, `roles/firewall`).
- Jellyfin, the arr apps, Immich and rustfin store absolute paths. The binds keep
  the old guests' `/mnt/nfs` paths; Jellyfin binds its state at the old `/config`.
- Journal: a bind of the host's `/var/log/journal/<machine-id>`, not `LinkJournal`
  (read-only under `PrivateUsers=no`). The host's Vector ships it as `container="proxmox"`.
- `/dev/dri` keeps the host's gids: the container's `render`/`video` are
  pinned to them. NixOS won't renumber an existing group; edit `/etc/group`.
