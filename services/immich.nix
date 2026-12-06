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
    machine-learning.environment = {
      MACHINE_LEARNING_CACHE_FOLDER = lib.mkForce "/mnt/nfs/immich/model-cache";
      HF_HOME = "/mnt/nfs/immich/model-cache/hf-cache";
      MACHINE_LEARNING_WORKERS = "1";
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
    # Below 2 GiB the API stalled for hours at MemoryHigh (2026-11-14).
    serviceConfig.MemoryHigh = "2G";
    serviceConfig.MemoryMax = "2560M";
  };
  systemd.services.immich-machine-learning = {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/immich/model-cache" ];
    serviceConfig.ReadWritePaths = [ "/mnt/nfs/immich/model-cache" ];
    serviceConfig.MemoryHigh = "3G";
    serviceConfig.MemoryMax = "4G";
  };
}
