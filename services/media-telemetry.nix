# Jellyfin playback (what is transcoded and why) and tdarr jobs as metrics
# (scripts/media-telemetry.py). The API key is a Jellyfin API key named
# fleet-telemetry (Dashboard → API Keys), in sops as jellyfin/api_key.
{ config, pkgs, ... }:
{
  sops.secrets."jellyfin/api_key" = { };

  systemd.services.media-telemetry = {
    after = [
      "jellyfin.service"
      "tdarr-server.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 ${../scripts/media-telemetry.py}";
      DynamicUser = true;
      # Writes /var/lib/prometheus-node-exporter (0775 root:node-exporter).
      SupplementaryGroups = [ "node-exporter" ];
      ReadWritePaths = [ "/var/lib/prometheus-node-exporter" ];
      LoadCredential = [ "jellyfin-api-key:${config.sops.secrets."jellyfin/api_key".path}" ];
      MemoryHigh = "24M";
      MemoryMax = "32M";
    };
  };
  systemd.timers.media-telemetry = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "2m";
    timerConfig.OnUnitActiveSec = "30s";
  };
}
