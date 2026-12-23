# GitLab (`services/gitlab.nix`, proxmox container)

Edge: `gitlab.alexmayers.co.za` → nginx `:8080` → Workhorse socket;
`registry.alexmayers.co.za` → registry `:5005`. No Git over SSH (unused).

- Packages: our copy of nixpkgs' (`packages/gitlab`). Bump to each release
  on the day with `make update-gitlab` ([updates.md](../runbooks/updates.md)).
  Never downgrade: the database migrates forward only.
- State: `/var/gitlab/state` = host `ssd/gitlab/state`; registry blobs:
  `/var/lib/gitlab-container-registry` = host `ssd/container-registry/registry`
  (owned by the container's `gitlab-container-registry`, 986:981).
- Database: `gitlab` in the container's [Postgres](postgres.md), over the
  socket. Redis is local (`redis-gitlab`).
- Secrets: `gitlab.*` in `secrets/proxmox/secrets.yaml`. `secret`, `otp`,
  `db_encryption_secret` and `active_record.*` must match the database: lose
  them and CI variables, 2FA and tokens are unreadable.
- Registry token key: made on first start in `/var/lib/gitlab-registry-keys`;
  safe to regenerate.
- Backups: `gitlab-backup.timer` at 03:00 (tarball includes the database),
  kept 48 h in `state/backup`, copied to `/mnt/nfs/backup-relay/gitlab_backups`.
  Registry blobs are not in it; ZFS snapshots cover them. Restore:
  [restore-gitlab.md](../runbooks/restore-gitlab.md).
- Deleting an image only removes its name. Its blobs stay on disk until
  `registry garbage-collect` runs, and nothing runs it.
- Email is off: the container has no mailer. To turn it on, set `services.gitlab.smtp`
  and `email_enabled`.
- Metrics: `:8080/-/metrics`, Sidekiq on `:8082`, registry on `:5001`. nixpkgs sets
  `sidekiq_exporter.enable`; GitLab reads `enabled`. Puma's files are in `/run/gitlab`,
  Sidekiq's in `/run/gitlab-sidekiq`: sharing one directory mixes and wipes them.
- API reads (glab, MR reviews): project token `fleet-api-read`, read_api, expires
  2027-12-09 (the instance maximum is 365 days), in sops as `gitlab/api_read_token`:
  `sops -d --extract '["gitlab"]["api_read_token"]' secrets/proxmox/secrets.yaml | glab auth login --hostname gitlab.alexmayers.co.za --stdin`
