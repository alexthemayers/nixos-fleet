# Pull-through caches for public container images, so CI doesn't hit their pull
# limits. GitLab's registry can't proxy; this one proxies one upstream per
# process. docs/services/registry-cache.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cacheDir = "/var/cache/registry-cache";
  # Ports are in fleet/apps/registry-cache-*.nix. Metrics are on port + 10,
  # loopback only (observability/prometheus.yml).
  port = name: config.fleet.apps."registry-cache-${name}".port;
  caches = {
    docker = {
      url = "https://registry-1.docker.io";
      # mirror.gcr.io is Google's copy of Docker Hub, with the same names.
      serves = [
        "docker.io"
        "mirror.gcr.io"
      ];
    };
    ghcr = {
      url = "https://ghcr.io";
      serves = [ "ghcr.io" ];
    };
    quay = {
      url = "https://quay.io";
      serves = [ "quay.io" ];
    };
    gcr = {
      url = "https://gcr.io";
      serves = [ "gcr.io" ];
    };
  };

  configFile =
    name: cache:
    pkgs.writeText "registry-cache-${name}.json" (
      builtins.toJSON {
        version = "0.1";
        # The app log has every request already.
        log.accesslog.disabled = true;
        storage = {
          filesystem.rootdirectory = "${cacheDir}/${name}";
          # Without it expired images stay on disk.
          delete.enabled = true;
        };
        http = {
          # Tailnet only (the host's firewall): bazzite's runner uses it too.
          addr = ":${toString (port name)}";
          debug = {
            addr = "127.0.0.1:${toString (port name + 10)}";
            prometheus.enabled = true;
          };
        };
        proxy = {
          remoteurl = cache.url;
          ttl = "168h";
        };
      }
    );

  # Podman asks the cache first and the real registry if that fails.
  mirror = port: location: ''
    [[registry]]
    location = "${location}"
    [[registry.mirror]]
    location = "127.0.0.1:${toString port}"
    insecure = true
  '';
  registriesConf = pkgs.writeText "gitlab-runner-registries.conf" (
    lib.concatStrings (
      lib.concatLists (lib.mapAttrsToList (name: cache: map (mirror (port name)) cache.serves) caches)
    )
  );
in
{
  users.users.registry-cache = {
    isSystemUser = true;
    group = "registry-cache";
  };
  users.groups.registry-cache = { };

  systemd.services =
    lib.mapAttrs' (
      name: cache:
      lib.nameValuePair "registry-cache-${name}" {
        description = "Pull-through cache of ${cache.url}";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        # Without the bind the images would fill the container's root volume.
        unitConfig.AssertPathIsMountPoint = cacheDir;
        # It exits if the upstream is down when it starts: keep trying.
        startLimitIntervalSec = 0;
        environment.OTEL_TRACES_EXPORTER = "none";
        serviceConfig = {
          ExecStart = "${pkgs.distribution}/bin/registry serve ${configFile name cache}";
          User = "registry-cache";
          Group = "registry-cache";
          CacheDirectory = "registry-cache/${name}";
          Restart = "on-failure";
          RestartSec = "30s";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
          # 52M after a few pulls; the same caps as GitLab's registry.
          MemoryHigh = "160M";
          MemoryMax = "200M";
        };
      }
    ) caches
    // {
      # CI only: Hermes's Podman may not connect to this machine.
      podman-ci.environment.CONTAINERS_REGISTRIES_CONF = "${registriesConf}";
    };
}
