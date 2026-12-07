# Nightly copy of the container's /var/lib to the ssd/proxmox-state dataset;
# the host's sanoid snapshots it daily (ansible/roles/zfs).
# 03:30: after the Postgres dumps and GitLab's backup. A failed run shows as a
# failed unit. --one-file-system skips the binds under /var/lib (the GitLab
# registry has its own dataset and snapshots). Prometheus and Loki are left
# out: a live copy of either is not restorable.
# Restore: docs/services/proxmox-container.md
{ lib, pkgs, ... }:
{
  systemd.services.state-backup = {
    description = "Copy /var/lib to ssd/proxmox-state";
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/proxmox-state" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.concatStringsSep " " [
        "${pkgs.rsync}/bin/rsync -aHAX --one-file-system --delete --delete-excluded"
        "--exclude=/prometheus2/ --exclude=/loki/"
        "/var/lib/ /mnt/nfs/proxmox-state/var-lib/"
      ];
      Nice = 19;
      IOSchedulingClass = "idle";
    };
  };
  systemd.timers.state-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 03:30:00";
      Persistent = true;
    };
  };
}
