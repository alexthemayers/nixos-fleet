# GitLab guest (`proxmox-gitlab-debian`, VM 110)

Debian 13 from `fleet.debian_guest` (`make debian-gitlab-check`,
`make deploy-debian-gitlab`). Retires in the move to the NixOS container.
Edge: `gitlab.alexmayers.co.za` → `:8080`, `registry.alexmayers.co.za` →
`:5005`.

- Omnibus `gitlab-ce` is held at the version in
  `inventory/host_vars/proxmox-gitlab-debian.yml`. Upgrade one required stop
  at a time with `make updates-gitlab` ([updates.md](../runbooks/updates.md)).
- Database: `gitlab` on `xcloud-postgres` via PgBouncer in transaction mode.
  No local Postgres.
- User `gitlab` is uid/gid 165 to match the data in the images.
- Storage: ext4 images on NFS from the Proxmox host, loop-mounted. `/mnt/ssd/gitlab/gitlab-state.img`
  → `/var/gitlab/state` (repos, uploads, artifacts);
  `/mnt/ssd/container-registry/container-registry.img` → registry blobs.
  The NFS server is the host's LAN address (`debian_guest_nfs_server`). The
  role never creates a missing image.
- Backups: `gitlab-backup.timer` at 03:00, rsynced to
  `backup-relay@proxmox:2222` (`ssd/backup-relay`). Restore: [restore-gitlab.md](../runbooks/restore-gitlab.md).
- Pull-through registry caches on `:5000`–`:5003` (docker, ghcr, quay, gcr)
  run as rootless Podman user `docker-registry` (994/980).
- Secrets: decrypted at apply time into `/etc/gitlab/gitlab-secrets.json`
  and root-only files; `gitlab.rb` only references them.
