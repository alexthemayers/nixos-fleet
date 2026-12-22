# wger (workouts, nutrition, body measurements): upstream's image and
# PowerSync, the mobile app's sync service, as rootless Podman under the wger
# user, both on the host network. Database `wger` in this container's
# Postgres. docs/services/wger.md
{ config, pkgs, ... }:
let
  port = 8099; # gunicorn; the edge reaches it through compress-proxy (18099)
  powersyncPort = 8100;
  powersyncMetricsPort = 9260;

  # PowerSync's sync rules must match the wger release: bump both together.
  syncRules = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/wger-project/docker/2.7.0/services/config-powersync/sync_rules.yaml";
    hash = "sha256-t1H9o19dcwNOnEbXi22gMbjBbe+UJhAXS8AH2hT3pl0=";
  };
  # `!env` reads PS_* variables (the database URIs carry a password).
  powersyncConfig = pkgs.writeText "powersync.yaml" ''
    telemetry:
      disable_telemetry_sharing: true
      prometheus_port: ${toString powersyncMetricsPort}
    replication:
      connections:
        - type: postgresql
          uri: !env PS_DATABASE_URI
          sslmode: disable
    storage:
      type: postgresql
      uri: !env PS_STORAGE_PG_URI
      sslmode: disable
    port: ${toString powersyncPort}
    # Upstream's workaround for PSYNC_S2305 on long nutrition logs.
    api:
      parameters:
        max_parameter_query_results: 10000
    sync_rules:
      path: /config/sync_rules.yaml
    client_auth:
      allow_local_jwks: true
      jwks_uri: http://127.0.0.1:${toString port}/api/v2/powersync-keys
      audience: ["powersync"]
  '';
in
{
  # SECRET_KEY, JWT_PUBLIC_KEY, JWT_PRIVATE_KEY
  sops.secrets."wger/env" = {
    owner = "wger";
    restartUnits = [ "podman-wger.service" ];
  };
  # PowerSync replicates from the `wger` role and keeps its state in the
  # `powersync` schema of the same database, over TCP: it can't use the socket.
  sops.templates."wger-powersync.env" = {
    owner = "wger";
    content = ''
      PS_DATABASE_URI=postgresql://wger:${
        config.sops.placeholder."postgres/wger_password"
      }@127.0.0.1:5432/wger
      PS_STORAGE_PG_URI=postgresql://wger:${
        config.sops.placeholder."postgres/wger_password"
      }@127.0.0.1:5432/wger
    '';
    restartUnits = [ "podman-wger-powersync.service" ];
  };

  virtualisation.podman.enable = true;
  # Inside nspawn (as for Hermes): no session keyring, read-only /proc/sys.
  virtualisation.containers.containersConf.settings.containers = {
    keyring = false;
    default_sysctls = [ ];
  };
  virtualisation.oci-containers.backend = "podman";

  virtualisation.oci-containers.containers.wger = {
    image = "docker.io/wger/server:2.7.0@sha256:1c5789b93bfe5eed0b7287255782d9177027b255de2b22b59f511a693a48db04";
    podman.user = "wger";
    volumes = [
      "/var/lib/wger/static:/home/wger/static"
      "/var/lib/wger/media:/home/wger/media"
      "/run/postgresql:/run/postgresql"
    ];
    environment = {
      SITE_URL = "https://fitness.alexmayers.co.za";
      CSRF_TRUSTED_ORIGINS = "https://fitness.alexmayers.co.za";
      X_FORWARDED_PROTO_HEADER_SET = "True";
      TIME_ZONE = "Africa/Johannesburg";
      TZ = "Africa/Johannesburg";
      WGER_PORT = toString port;
      # The entrypoint runs collectstatic only when this reads "False".
      DJANGO_DEBUG = "False";
      # Without it the entrypoint runs Django's development server.
      WGER_USE_GUNICORN = "True";
      # One worker: sessions and routines are cached in its memory, and a
      # second worker would serve stale ones.
      GUNICORN_CMD_ARGS = "--workers 1 --threads 4 --worker-class gthread --timeout 240";

      # Peer auth over the socket: the image's uid 1000 is our wger on disk.
      DJANGO_DB_ENGINE = "django.db.backends.postgresql";
      DJANGO_DB_HOST = "/run/postgresql";
      DJANGO_DB_DATABASE = "wger";
      DJANGO_DB_USER = "wger";
      DJANGO_PERFORM_MIGRATIONS = "True";

      # Keycloak only; accounts come from the first SSO login.
      WGER_SOCIAL_PROVIDERS = "openid_connect";
      ALLOW_REGISTRATION = "False";
      ALLOW_GUEST_USERS = "False";
      WGER_SHOW_APP_STORE_LINKS = "False";

      # xcloud-caddy sets X-Forwarded-For to the client alone and
      # compress-proxy passes it on, so it holds one trustworthy address.
      AXES_IPWARE_META_PRECEDENCE_ORDER = "HTTP_X_FORWARDED_FOR,REMOTE_ADDR";
      # Count failed logins in Postgres: the default needs a shared cache.
      AXES_HANDLER = "axes.handlers.database.AxesDatabaseHandler";

      # No Celery or Redis: exercises sync at each start, ingredients by hand
      # (docs/services/wger.md). The cache is each worker's own memory.
      USE_CELERY = "False";
      SYNC_EXERCISES_ON_STARTUP = "True";
      DOWNLOAD_EXERCISE_IMAGES_ON_STARTUP = "True";

      # Scraped on loopback; compress-proxy hides /prometheus/ from the edge.
      EXPOSE_PROMETHEUS_METRICS = "True";
    };
    environmentFiles = [ config.sops.secrets."wger/env".path ];
    extraOptions = [
      "--network=host"
      # nspawn covers parts of /proc, which a rootless container can't mount.
      "--pid=host"
      "--userns=keep-id:uid=1000,gid=1000"
      "--memory=1g"
    ];
  };

  virtualisation.oci-containers.containers.wger-powersync = {
    image = "docker.io/journeyapps/powersync-service:1.31.1@sha256:c08305a4f413291589de54b1b0ab08dcf41cac8eeb6bb07c81713271f65db62d";
    podman.user = "wger";
    cmd = [
      "start"
      "-r"
      "unified"
    ];
    volumes = [
      "${powersyncConfig}:/config/powersync.yaml:ro"
      "${syncRules}:/config/sync_rules.yaml:ro"
    ];
    environment.POWERSYNC_CONFIG_PATH = "/config/powersync.yaml";
    environmentFiles = [ config.sops.templates."wger-powersync.env".path ];
    dependsOn = [ "wger" ];
    extraOptions = [
      "--network=host"
      "--pid=host"
      "--memory=512m"
    ];
  };

  systemd.services.podman-wger = {
    after = [
      "postgresql.target"
      "user@2002.service"
    ];
    # Without its user manager podman fails every 5 s ("sd-bus call:
    # Permission denied") until someone starts it (Invidious, 2026-12-21).
    requires = [
      "postgresql.target"
      "user@2002.service"
    ];
    # Its container sometimes dies on SIGTERM rather than exiting: podman
    # then exits 143 on a clean stop (2026-12-17), as hermes does.
    serviceConfig.SuccessExitStatus = [ 143 ];
    preStart = ''
      install -d -m 755 /var/lib/wger/static /var/lib/wger/media
    '';
  };
  # Rootless: wger's user manager owns the containers' cgroups. Stop before
  # it at shutdown, or it kills them under podman.
  systemd.services.podman-wger-powersync.after = [
    "postgresql.target"
    "user@2002.service"
  ];

  # compress-proxy's vhost for this app. Caddy runs these `handle`s before
  # its bare reverse_proxy to gunicorn.
  services.caddy.virtualHosts."http://:${toString (port + 10000)}".extraConfig = ''
    handle /static/* {
      root * /var/lib/wger
      file_server
    }
    handle /media/* {
      root * /var/lib/wger
      file_server
    }
    handle /prometheus/* {
      respond 404
    }
    # The app's long-lived sync stream: never buffered.
    handle_path /ps/* {
      reverse_proxy 127.0.0.1:${toString powersyncPort} {
        flush_interval -1
      }
    }
  '';

  # Numbers are shared with the Proxmox host (PrivateUsers=no): 2002 and
  # 431072-496607 are unused on both sides (2001 is gitlab-runner).
  users.users.wger = {
    isSystemUser = true;
    uid = 2002;
    group = "wger";
    home = "/var/lib/wger";
    homeMode = "755"; # Caddy serves static/ and media/
    createHome = true;
    # Keeps /run/user/2002, where rootless Podman keeps its runtime state.
    linger = true;
    subUidRanges = [
      {
        startUid = 431072;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 431072;
        count = 65536;
      }
    ];
  };
  users.groups.wger.gid = 2002;
}
