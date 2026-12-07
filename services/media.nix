# The arr stack. Config and SQLite are local (/var/lib/<app>); the library
# and downloads are the hdd/media dataset, bound in at /mnt/nfs/media. Every
# app that writes there is in group `media`, with a group-writable umask; the
# library's directories are setgid media. docs/services/media-automation.md
{ lib, pkgs, ... }:
let
  # Same caps as the old guest; the apps sat comfortably inside them.
  limits = high: max: {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    serviceConfig.MemoryHigh = high;
    serviceConfig.MemoryMax = max;
  };
  # The apps that write to the library: group media, group-writable files.
  writesMedia = {
    serviceConfig.SupplementaryGroups = [ "media" ];
    serviceConfig.UMask = lib.mkForce "0002";
  };
in
{
  users.groups.media = { };

  services.sonarr.enable = true; # :8989
  services.radarr.enable = true; # :7878
  services.prowlarr.enable = true; # :9696
  services.bazarr.enable = true; # :6767
  services.flaresolverr.enable = true; # :8191
  services.qbittorrent = {
    enable = true;
    webuiPort = 8081;
    torrentingPort = 41666;
  };

  # Web UI :8265, server :8266. State restored from the old guest (2026-12-06).
  # The Fleet AV1 flow re-encodes Movies in place on the iGPU (av1_qsv).
  # Tdarr is unfree; the container allows only these.
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "tdarr"
      "tdarr-server"
      "tdarr-node"
    ];
  services.tdarr = {
    enable = true;
    libraryDir = [ "/mnt/nfs/media" ];
    nodes.main = {
      startPaused = false;
      workers = {
        transcodeGPU = 1;
        transcodeCPU = 0;
        healthcheckGPU = 1;
        healthcheckCPU = 1;
      };
    };
  };

  systemd.services = {
    sonarr = lib.recursiveUpdate (limits "768M" "1G") writesMedia;
    radarr = lib.recursiveUpdate (limits "768M" "1G") writesMedia;
    prowlarr = limits "512M" "768M";
    bazarr = lib.recursiveUpdate (limits "384M" "512M") writesMedia;
    qbittorrent = lib.recursiveUpdate (limits "640M" "1G") writesMedia;
    flaresolverr = lib.recursiveUpdate (limits "1G" "2G") { unitConfig.RequiresMountsFor = [ ]; };
    tdarr-server = writesMedia // {
      unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    };
    # Night only (00:00-07:00, the timers below): a day of AV1 encodes held
    # the CPU at 92-98 C, the heat soak behind past hard resets
    # (docs/runbooks/proxmox-hardware-crash.md). A job cut off at 07:00 requeues.
    tdarr-node-main = lib.recursiveUpdate writesMedia {
      wantedBy = lib.mkForce [ ];
      unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
      serviceConfig.SupplementaryGroups = [
        "media"
        "render" # /dev/dri for av1_qsv
        "video"
      ];
    };
    tdarr-night-start = {
      serviceConfig.Type = "oneshot";
      serviceConfig.ExecStart = "${pkgs.systemd}/bin/systemctl start tdarr-node-main.service";
    };
    tdarr-night-stop = {
      serviceConfig.Type = "oneshot";
      serviceConfig.ExecStart = "${pkgs.systemd}/bin/systemctl stop tdarr-node-main.service";
    };
  };
  # The flow copies each original here before replacing it. Kept 2 days;
  # sanoid's daily snapshots hold them a week longer.
  systemd.tmpfiles.rules = [ "e /mnt/nfs/media/arr-stack/tdarr/backup - - - 2d" ];
  systemd.timers.tdarr-night-start = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 00:00:00";
  };
  systemd.timers.tdarr-night-stop = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 07:00:00";
  };
}
