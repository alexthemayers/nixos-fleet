# Immich. Photos (hdd/photos) and the model cache (ssd/immich/model-cache) are
# bound in at the old guest's /mnt/nfs paths (the database stores them).
# Database on xcloud-postgres; Redis is local.
# Machine learning runs on the iGPU: nixpkgs' onnxruntime has OpenVINO.
# docs/services/apps.md
{ config, lib, ... }:
{
  sops.secrets."immich/env" = {
    owner = "immich";
    restartUnits = [ "immich-server.service" ];
  };

  services.immich = {
    enable = true;
    host = "0.0.0.0";
    port = 2283;
    secretsFile = config.sops.secrets."immich/env".path; # DB_PASSWORD
    mediaLocation = "/mnt/nfs/immich/photos";
    database = {
      enable = false;
      createDB = false;
      host = "xcloud-postgres";
      port = 5432;
      user = "immich";
      name = "immich";
    };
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

  fleet.waitFor.postgres.immich.forServices = [ "immich-server.service" ];

  systemd.services.immich-server = {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/immich/photos" ];
    serviceConfig.ReadWritePaths = [ "/mnt/nfs/immich/photos" ];
    # At 2 GiB thumbnail jobs held it at MemoryHigh and pushed ~1 GiB into
    # the host's swap (2026-12-07); below 2 GiB the API stalled for hours.
    serviceConfig.MemoryHigh = "7G";
    serviceConfig.MemoryMax = "8960M";
  };
  systemd.services.redis-immich.serviceConfig = {
    MemoryHigh = "176M";
    MemoryMax = "224M";
  };
  systemd.services.immich-machine-learning = {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/immich/model-cache" ];
    serviceConfig.ReadWritePaths = [ "/mnt/nfs/immich/model-cache" ];
    serviceConfig.MemoryHigh = "2432M";
    serviceConfig.MemoryMax = "3G";
  };
}
