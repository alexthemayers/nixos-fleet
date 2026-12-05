# Builder guest (`proxmox-dev`, VM 112)

Debian 13 from `fleet.debian_guest` (`make debian-dev-check`,
`make deploy-debian-dev`). MagicDNS name `proxmox-dev`. Retires in the move
to the NixOS container.

- **Nix builder:** multi-user Nix; all x86 NixOS deploys run here over
  `ssh -A` ([deployments.md](../deployments.md)).
- **backup-relay:** user `backup-relay` owns `/var/backup-relay/`
  (`postgres_backups` kept 30 d, `gitlab_backups` 14 d). It is the only backup
  target, and it sits on the same box as what it backs up.
- **Router API:** `make router-status` / `make reboot-router` run
  `scripts/router-reboot.py` here
  ([router-reboot.md](../runbooks/router-reboot.md)).
- **No CI runner:** the old runner was torn down (still registered in
  GitLab). CI runs on the operator's own machine.
