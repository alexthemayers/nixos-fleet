# Restore GitLab (proxmox container)

Not drill-tested. Budget hours. Run inside the container.

> - The tarball includes its own database dump. Don't also restore the
>   `gitlab` database from [restore-postgres.md](restore-postgres.md).
> - Registry blobs are not in the tarball: roll back the host's
>   `ssd/container-registry/registry` snapshot.
> - The `gitlab.*` secrets in `secrets/proxmox/secrets.yaml` must be the ones
>   the backup was taken with.

Backups: `/mnt/nfs/backup-relay/gitlab_backups/` (host
`/mnt/ssd/backup-relay/gitlab_backups/`). The version in the name must equal
the running GitLab: pin `make update-gitlab VERSION=<x.y.z>` first if not.

1. Copy the tarball to `/var/gitlab/state/backup/`, owned by `gitlab`.
2. `systemctl stop gitlab gitlab-sidekiq`
3. `gitlab-rake gitlab:backup:restore BACKUP=<timestamp_..._version>`
4. `systemctl start gitlab.target`, then
   `gitlab-rake gitlab:check SANITIZE=true`.
