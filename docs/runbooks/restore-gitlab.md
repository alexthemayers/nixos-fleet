# Restore GitLab (`proxmox-gitlab-debian`)

Not drill-tested. Budget hours.

> - The GitLab tarball includes its own database dump. Don't also restore the
>   `gitlab` database from [restore-postgres.md](restore-postgres.md).
> - Registry blobs are not in the tarball; they live on the NFS-backed
>   `/mnt/ssd/container-registry` image.

State: the ext4 image mounted at `/var/gitlab/state` (on NFS). Backups:
`gitlab-backup.timer` at 03:00, rsynced to
`backup-relay@proxmox:2222`, i.e. `/mnt/ssd/backup-relay/gitlab_backups/` on the host (`/mnt/nfs/backup-relay` in the proxmox container).

1. Copy the tarball to `/var/gitlab/state/backup/`.
2. `gitlab-ctl stop puma && gitlab-ctl stop sidekiq`
3. `gitlab-backup restore BACKUP=<timestamp>`
4. The secrets in `secrets/proxmox-gitlab-debian/secrets.yaml` (`gitlab.secret`,
   `db_encryption_secret`, `active_record.*`) must match the backup; redeploy
   with `make deploy-debian-gitlab`.
5. `gitlab-ctl restart`, then `gitlab-rake gitlab:check SANITIZE=true`.
