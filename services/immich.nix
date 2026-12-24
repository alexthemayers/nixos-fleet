# Immich. Photos (hdd/photos) and the model cache (ssd/immich/model-cache) are
# bound in at the old guest's /mnt/nfs paths (the database stores them).
# Database (with its vector extensions) and Redis are local.
# Machine learning runs on the iGPU: nixpkgs' onnxruntime has OpenVINO.
# docs/services/apps.md
{ config, lib, ... }:
{
  # Our copy (packages/immich): nixpkgs lags majors.
  nixpkgs.overlays = [ (final: prev: import ../packages/immich final) ];
  services.immich = {
    enable = true;
    host = "0.0.0.0";
    port = 2283;
    mediaLocation = "/mnt/nfs/immich/photos";
    database.enable = true;
    accelerationDevices = [ "/dev/dri/renderD128" ];
    # Prometheus metrics. The defaults (8081, 8082) are qBittorrent's and
    # GitLab Sidekiq's.
    environment = {
      IMMICH_TELEMETRY_INCLUDE = "all";
      IMMICH_API_METRICS_PORT = "8091";
      IMMICH_MICROSERVICES_METRICS_PORT = "8092";
    };
    machine-learning.environment = {
      MACHINE_LEARNING_CACHE_FOLDER = lib.mkForce "/mnt/nfs/immich/model-cache";
      HF_HOME = "/mnt/nfs/immich/model-cache/hf-cache";
      MACHINE_LEARNING_WORKERS = "1";
      # gunicorn's control socket goes in $HOME (/var/empty) and logs an
      # error on every worker restart. Nothing uses it.
      GUNICORN_CMD_ARGS = "--no-control-socket";
    };
  };
  users.users.immich.extraGroups = [
    "render"
    "video"
  ];

  systemd.services.immich-server = {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/immich/photos" ];
    serviceConfig.ReadWritePaths = [ "/mnt/nfs/immich/photos" ];
    # At 2 GiB thumbnail jobs held it at MemoryHigh and pushed ~1 GiB into
    # the host's swap (2026-12-07); below 2 GiB the API stalled for hours.
    serviceConfig.MemoryHigh = "4G";
    serviceConfig.MemoryMax = "5G";
  };
  # 113M of its own at a 112M cap (2026-12-24).
  systemd.services.redis-immich.serviceConfig = {
    MemoryHigh = "192M";
    MemoryMax = "240M";
    Restart = "on-failure";
    RestartSec = "5s";
  };
  systemd.services.immich-machine-learning = {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/immich/model-cache" ];
    serviceConfig.ReadWritePaths = [ "/mnt/nfs/immich/model-cache" ];
    # 1790M peak (1518M its own) at 1792M (2026-12-19).
    serviceConfig.MemoryHigh = "2432M";
    serviceConfig.MemoryMax = "3040M";
  };
}
