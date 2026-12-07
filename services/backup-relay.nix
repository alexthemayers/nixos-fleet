# backup-relay: xcloud-postgres pushes its nightly dumps here over SSH (port
# 2222); GitLab's backup copies its tarball in locally. Files land on the
# ssd/backup-relay dataset.
# docs/runbooks/restore-postgres.md
{ pkgs, ... }:
{
  users.groups.backup-relay = { };
  users.users.backup-relay = {
    isSystemUser = true;
    group = "backup-relay";
    home = "/mnt/nfs/backup-relay";
    shell = pkgs.bashInteractive; # rsync over SSH needs a shell
    # xcloud-postgres may only rsync into postgres_backups, write-only: it
    # can't read GitLab's backups or get a shell.
    openssh.authorizedKeys.keys = [
      ''restrict,command="${pkgs.rrsync}/bin/rrsync -wo /mnt/nfs/backup-relay/postgres_backups" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIJAdeXwPDMiXhIbG8y4RwEiuIcHKsk2N08DC6KA85qQ postgres@xcloud-postgres''
    ];
  };
  environment.systemPackages = [ pkgs.rsync ];

  # Retention: the daily tmpfiles clean removes files older than this.
  systemd.tmpfiles.rules = [
    "d /mnt/nfs/backup-relay/postgres_backups 0755 backup-relay backup-relay 30d"
    "d /mnt/nfs/backup-relay/gitlab_backups 0755 backup-relay backup-relay 14d"
  ];
}
