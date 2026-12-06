# Nightly copy of the container's /var/lib to the ssd/proxmox-state dataset;
# the host's sanoid snapshots it daily (ansible/roles/zfs).
# 03:00: after the Postgres dumps. A failed run shows as a failed unit.
# Restore: docs/services/proxmox-container.md
{ pkgs, ... }:
{
  systemd.services.state-backup = {
    description = "Copy /var/lib to ssd/proxmox-state";
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/proxmox-state" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.rsync}/bin/rsync -aHAX --delete /var/lib/ /mnt/nfs/proxmox-state/var-lib/";
      Nice = 19;
      IOSchedulingClass = "idle";
    };
  };
  systemd.timers.state-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 03:00:00";
      Persistent = true;
    };
  };
}
