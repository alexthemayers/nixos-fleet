# Publishes memory.high throttling and per-unit memory (UnitMemoryThrottled,
# cap sizing). systemd says "active" while a unit stuck at MemoryHigh serves
# nothing. The proxmox container and the cloud VMs; the host: roles/monitoring.
{ pkgs, ... }:
{
  systemd.services.unit-memory-throttle = {
    path = [
      pkgs.gawk
      pkgs.coreutils
    ];
    serviceConfig.Type = "oneshot";
    serviceConfig.ExecStart = "${pkgs.bash}/bin/bash ${../scripts/unit-memory-throttle.sh}";
  };
  systemd.timers.unit-memory-throttle = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "1m";
    timerConfig.OnUnitActiveSec = "30s";
  };
}
