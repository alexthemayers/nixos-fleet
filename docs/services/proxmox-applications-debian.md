# Applications guest (`proxmox-applications-debian`, VM 109)

Debian 13, built and maintained by `fleet.debian_guest`
(`make debian-guest-check`, `make deploy-debian-guest`). Retires in the move
to the NixOS container on the host. 6 cores, 12 GiB, 100 GiB raw root on
TrueNAS NFS, one X710 VF, the whole iGPU (`hostpci1: 00:02.0`, `xe` driver).

Apps are rootless Podman system units (`User=<app>`, `podman run`, images
pinned by digest in `roles/apps/defaults/main.yml`): Jellyfin, Immich,
Keycloak, Vaultwarden, Vikunja, Paperless, Actual, the arr stack, qBittorrent,
FlareSolverr, Tdarr, rustfin, OpenArena, Luanti. Data is on TrueNAS NFS under
`/mnt/nfs/*`, except `/var/lib/vaultwarden`, `/etc/vikunja/files`,
`/var/lib/rustfin` and Immich's local Redis, which are on the root disk.

Gotchas:
- NFS mounts wait for `tailscaled` **and** `wait-truenas.service`, because
  `truenas-scale` resolves via MagicDNS, which isn't up at first.
- No `x-systemd.idle-timeout` on app mounts: an idle unmount cleanly stops
  units that `Requires` them, and `Restart=on-failure` won't restart them.
- Locally built images (`localhost/fleet-*`) get no unattended upgrades: bump
  the package pin and tag together, deploy, restart the unit.
- `tailscale up --hostname=proxmox-applications-debian` is manual, with an
  auth key from the operator.
