# Nightly copy of the container's /var/lib to TrueNAS, which snapshots it.
# 03:00: after the Postgres dumps. A failed run shows as a failed unit.
# Restore: docs/services/proxmox-container.md
{ pkgs, ... }:
{
  systemd.services.state-backup = {
    description = "Copy /var/lib to TrueNAS";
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
