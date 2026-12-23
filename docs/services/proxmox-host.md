# Proxmox host (`proxmox`, 192.168.3.100)

Debian with Proxmox's kernel and ZFS packages only (the rest of PVE was removed
2026-12), managed by `ansible/proxmox.yml` (`make proxmox-host-check`, then
`make deploy-proxmox-host`). No guests: every app is the [proxmox container](proxmox-container.md).

- **Hardware:** Gigabyte B860I (BIOS F10), Core Ultra 5 225, 94 GiB, one 238 GiB
  NVMe (VG `pve`: root 69G, thin pool `data` 141G). X710 at 1 Gb/s: `vmbr0`
  (IPv4, MTU 1500) on port 1; port 2 carries only IPv6 (the router's RA, default
  route). The iGPU (`xe`) is the container's.
- **Pools** (`roles/zfs`) under `/mnt`: `hdd` (2× 26 TB mirror: media, photos,
  documents), `ssd` (2× 1 TB mirror: Postgres, GitLab, backups, container state,
  Immich thumbnails). ARC capped at 40 GiB, keeps 16 GiB free. Sanoid snapshots
  all but `ssd/gitlab-runner`, `ssd/gitlab-runner-cache`, `ssd/registry-cache`, `ssd/rustfin-cache` and `ssd/*-incomplete` daily at 23:30 UTC (7 kept).
  `ssd` is trimmed by Debian's cron and `autotrim` (untrimmed, writes fell to
  16 MB/s). Scrubs: second Sunday 08:00 (`/etc/cron.d/fleet-zfs-scrub`).
- **NFS:** `media`, `documents` and `code` exported (v3/v4) to the `nfs_clients`
  MagicDNS names only, squashed to uid 3000 (the data's owner). Add a laptop by
  its `*.bee-phrygian.ts.net` name; the host's resolver must stay on MagicDNS
  (`nfs-server` waits up to a minute for the names at boot).
- **Firewall:** `fleet_host` nftables: inbound only on `tailscale0`, LAN SSH, UDP 41639.
  SSH takes keys only; root's password is for the console.
- **Monitoring:** node/systemd/smartctl exporters, Vector, hardware timers,
  Tailscale client metrics on `:9251`; ZFS in Grafana `zfs`, alerts `Zfs*`.
- **Upkeep:** `unattended-upgrades` installs Debian security updates nightly
  (no reboots); Nix GC runs daily and below 10 GiB free; journals cap at 500M.

Gotchas:
- Network changes are written, not applied: review, then `ifreload -a`.
  Kernel and modprobe changes need a reboot.
- DKMS (`r8125`) must build before a reboot ([updates.md](../runbooks/updates.md));
  hard resets: [proxmox-hardware-crash.md](../runbooks/proxmox-hardware-crash.md).
