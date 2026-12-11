# backup-relay: the ssd/backup-relay dataset, where GitLab's backup copies its
# tarball and Postgres writes its nightly dumps (services/postgres.nix).
# docs/runbooks/restore-postgres.md
{ ... }:
{
  users.groups.backup-relay = { };
  users.users.backup-relay = {
    isSystemUser = true;
    group = "backup-relay";
    home = "/mnt/nfs/backup-relay";
  };

  # Retention: the daily tmpfiles clean removes files older than this.
  systemd.tmpfiles.rules = [
    "d /mnt/nfs/backup-relay/gitlab_backups 0755 backup-relay backup-relay 14d"
  ];
}
