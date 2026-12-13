# Proxmox host (`proxmox`, 192.168.3.100)

Debian with Proxmox's kernel and ZFS packages only (the rest of PVE, web UI
included, was removed 2026-12), managed by `ansible/proxmox.yml`
(`make proxmox-host-check`, then `make deploy-proxmox-host`).

- **Hardware:** Gigabyte B860I (BIOS F10), Core Ultra 5 225, 94 GiB, one
  238 GiB NVMe (VG `pve`: root 69G, thin pool `data` 141G). X710 at 1 Gb/s
  (the router's ports): `vmbr0` (IPv4, MTU 1500) on port 1; port 2 is cabled
  too and carries only IPv6 (the router's RA, default route). The iGPU (`xe`)
  is the container's.
- **Pools** (`roles/zfs`, TrueNAS's until 2026-12) under `/mnt`: `hdd` (2× 26 TB
  mirror: media, photos, documents), `ssd` (2× 1 TB mirror:
  Postgres, GitLab, backups, container state, Immich thumbnails, Tdarr's
  cache). ARC capped at 40 GiB and keeps 16 GiB free. Sanoid snapshots every dataset but
  `ssd/tdarr-cache` daily at 23:30 (7 kept); Debian's cron trims `ssd`
  (opted in; also `autotrim`: untrimmed, its writes fell to 16 MB/s). Scrubs start
  the second Sunday at 08:00 and pause 23:30–08:00 (`/etc/cron.d/fleet-zfs-scrub`;
  Debian's scrub is off per pool); a scrub's queue is capped at ~1.2 GiB. Grafana `zfs`;
  alerts `ZfsPool*`, `ZfsDeviceErrors`, `ZfsDataErrors`, `ZfsScrubStale`.
- **NFS:** `media`, `documents` and `code` exported (v3/v4) to the
  `nfs_clients` MagicDNS names only, squashed to uid 3000 (the data's
  owner). Add a laptop by its `*.bee-phrygian.ts.net` name; matching needs
  the host's resolver to stay on MagicDNS.
- **Guests:** none. Every app is the [proxmox container](proxmox-container.md).
- **Firewall:** `fleet_host` nftables: inbound only on `tailscale0`, LAN SSH
  and Tailscale's UDP 41639.
- **Monitoring:** node/systemd/smartctl exporters, Vector, hardware timers,
  Tailscale client metrics on `:9251`.
- **Upkeep:** `unattended-upgrades` installs Debian security updates nightly
  (no reboots); Nix GC runs daily and below 10 GiB free; journals cap at 500M.

Gotchas:
- Network changes are written, not applied: review, then `ifreload -a`.
  Kernel and modprobe changes need a reboot.
- `node_reboot_required` never fires: Proxmox kernels don't write the flag file.
- DKMS (`r8125`) must build before a reboot ([updates.md](../runbooks/updates.md));
  hard resets: [proxmox-hardware-crash.md](../runbooks/proxmox-hardware-crash.md).
