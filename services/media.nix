# The arr stack. Config and SQLite are local (/var/lib/<app>); the library
# and downloads are NFS. TrueNAS maps every NFS client to root, so users and
# groups don't matter there. docs/services/media-automation.md
{ lib, ... }:
let
  # Same caps as the old guest; the apps sat comfortably inside them.
  limits = high: max: {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    serviceConfig.MemoryHigh = high;
    serviceConfig.MemoryMax = max;
  };
in
{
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

  systemd.services = {
    sonarr = limits "768M" "1G";
    radarr = limits "768M" "1G";
    prowlarr = limits "512M" "768M";
    bazarr = limits "384M" "512M";
    qbittorrent = limits "640M" "1G";
    flaresolverr = lib.recursiveUpdate (limits "1G" "2G") { unitConfig.RequiresMountsFor = [ ]; };
  };
}
