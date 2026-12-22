# Metrics, alerts, logs and dashboards. The config files live in
# observability/ and are used as they are. docs/services/observability.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  secret = name: config.sops.placeholder.${name};
  # Plain units for the small exporters: one binary, one port, no state.
  exporter = bin: args: {
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      ExecStart = "${bin} ${lib.escapeShellArgs args}";
      DynamicUser = true;
      Restart = "always";
      RestartSec = "10s";
      MemoryHigh = "80M";
      MemoryMax = "112M";
    };
  };
in
{
  sops.secrets = {
    "grafana/admin_password".owner = "grafana";
    "grafana/secret_key".owner = "grafana";
    "grafana/oauth_secret".owner = "grafana";
    "ntfy/alertmanager_password" = { };
    "oauth2-proxy/blackbox_token" = { };
    "tailscale/exporter_env" = { };
  };

  # ---- Prometheus (:9090), 62 days local ----
  environment.etc."prometheus/rules.yaml".source = ../observability/rules.yaml;
  # Blackbox targets come from fleet/apps (probe.public / probe.internal), so
  # adding or removing an app changes its probe. Prometheus re-reads these.
  # Each target carries `service` (the app's name) for Alertmanager's
  # inhibit rules (observability/alertmanager.yml).
  environment.etc."prometheus/probes-public.json".text = builtins.toJSON (
    lib.mapAttrsToList (name: app: {
      targets = [ "${app.edge.scheme}://${app.edge.domain}${app.probe.path}" ];
      labels.service = name;
    }) (lib.filterAttrs (_: app: app.probe.public && app.edge != null) config.fleet.apps)
  );
  environment.etc."prometheus/probes-internal.json".text = builtins.toJSON (
    lib.mapAttrsToList (name: app: {
      targets = [ "http://${app.host}:${toString app.port}" ];
      labels.service = name;
    }) (lib.filterAttrs (_: app: app.probe.internal) config.fleet.apps)
  );
  services.prometheus = {
    enable = true;
    port = 9090;
    retentionTime = "62d";
    configText = builtins.readFile ../observability/prometheus.yml;
    # The rules file is outside the build sandbox; check the syntax only.
    checkConfig = "syntax-only";
    extraFlags = [ "--log.format=json" ];
  };
  systemd.services.prometheus = {
    restartTriggers = [ config.environment.etc."prometheus/rules.yaml".source ];
    serviceConfig.MemoryHigh = "2176M";
    serviceConfig.MemoryMax = "2816M";
  };

  # ---- ffmpeg per process (:9256, loopback) ----
  # CPU, memory and count of Jellyfin's and tdarr's ffmpeg/ffprobe, grouped by
  # user: ffmpeg-hls:jellyfin (playback), ffmpeg:jellyfin (scheduled tasks),
  # ffmpeg:tdarr. Playback on the CPU with the GPU's video engine idle is a
  # software fallback (JellyfinTranscodeInSoftware).
  services.prometheus.exporters.process = {
    enable = true;
    listenAddress = "127.0.0.1";
    # First match wins. Jellyfin's playback transcodes write HLS; its
    # scheduled trickplay and chapter-image jobs run ffmpeg too, and can hold
    # cores for minutes in software at night: keep them apart.
    settings.process_names = [
      {
        name = "ffmpeg-hls:{{.Username}}";
        comm = [ "ffmpeg" ];
        cmdline = [ "-f hls" ];
      }
      {
        name = "{{.Comm}}:{{.Username}}";
        comm = [
          "ffmpeg"
          "ffprobe"
        ];
      }
    ];
  };
  systemd.services.prometheus-process-exporter.serviceConfig.MemoryHigh = "40M";
  systemd.services.prometheus-process-exporter.serviceConfig.MemoryMax = "56M";

  # ---- Alertmanager (:9093) → webhook (:8095) → ntfy ----
  services.prometheus.alertmanager = {
    enable = true;
    port = 9093;
    configText = builtins.readFile ../observability/alertmanager.yml;
    checkConfig = false;
    extraFlags = [ "--cluster.listen-address=127.0.0.1:9094" ];
  };
  systemd.services.alertmanager.serviceConfig.MemoryHigh = "80M";
  systemd.services.alertmanager.serviceConfig.MemoryMax = "112M";
  sops.templates."alertmanager-ntfy.env".content = ''
    NTFY_PASSWORD=${secret "ntfy/alertmanager_password"}
  '';
  systemd.services.alertmanager-ntfy = {
    description = "Alertmanager to ntfy";
    wantedBy = [ "multi-user.target" ];
    after = [ "ntfy-sh.service" ];
    environment = {
      NTFY_BASE = "http://127.0.0.1:2586";
      NTFY_GROUP_LISTEN = "127.0.0.1:8095";
    };
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${../observability/alertmanager-ntfy.py}";
      EnvironmentFile = config.sops.templates."alertmanager-ntfy.env".path;
      DynamicUser = true;
      Restart = "always";
      MemoryHigh = "32M";
      MemoryMax = "40M";
    };
  };

  # ---- ntfy (:2586) ----
  services.ntfy-sh = {
    enable = true;
    # Forced whole: nixpkgs defaults auth-file and cache-file, which ntfy
    # refuses next to database-url (null is a type error).
    settings = lib.mkForce {
      base-url = "https://ntfy.alexmayers.co.za";
      listen-http = ":2586";
      behind-proxy = true;
      upstream-base-url = "https://ntfy.sh";
      auth-default-access = "deny-all";
      # Users, ACLs, tokens and the message cache: database ntfy-sh on the
      # socket, peer auth as the DynamicUser.
      database-url = "postgres:///ntfy-sh?host=/run/postgresql&user=ntfy-sh";
      attachment-cache-dir = "/var/lib/ntfy-sh/attachments";
      log-level = "info";
      enable-metrics = true;
    };
  };
  systemd.services.ntfy-sh.serviceConfig.MemoryHigh = "96M";
  systemd.services.ntfy-sh.serviceConfig.MemoryMax = "128M";
  systemd.services.ntfy-sh.serviceConfig.Restart = "on-failure";
  systemd.services.ntfy-sh.after = [ "postgresql.target" ];
  systemd.services.ntfy-sh.requires = [ "postgresql.target" ];

  # ---- Loki (:3100), 62 days local ----
  services.loki = {
    enable = true;
    configFile = ../observability/loki.yml;
  };
  systemd.services.loki.serviceConfig.MemoryHigh = "1408M";
  systemd.services.loki.serviceConfig.MemoryMax = "1792M";

  # ---- Grafana (:3000). Its database is local (socket, peer auth). ----
  services.grafana = {
    enable = true;
    settings = {
      server = {
        http_addr = "0.0.0.0";
        http_port = 3000;
        domain = "grafana.alexmayers.co.za";
        root_url = "https://grafana.alexmayers.co.za/";
      };
      live.allowed_origins = "https://grafana.alexmayers.co.za";
      # Grafana installs this advert by itself. Its sidebar reopens on every
      # page and covers the whole screen on a phone.
      plugins.disable_plugins = "grafana-assistantonboarding-app";
      "log.console".format = "json";
      # One warns twice a minute that it found zero search manifests; the
      # other logs a feature flag every 10 minutes, with an empty "ErrorCode".
      log.filters = "search-manifest-watcher:error plugins.update.checker:warn";
      database = {
        type = "postgres";
        host = "/run/postgresql";
        name = "grafana";
        user = "grafana";
      };
      security = {
        admin_email = "a.mayers102@gmail.com";
        admin_password = "$__file{${config.sops.secrets."grafana/admin_password".path}}";
        secret_key = "$__file{${config.sops.secrets."grafana/secret_key".path}}";
      };
      auth = {
        login_maximum_inactive_lifetime_duration = "30m";
        login_maximum_lifetime_duration = "10h";
      };
      "auth.generic_oauth" =
        let
          kc = "https://identity.alexmayers.co.za/realms/master/protocol/openid-connect";
        in
        {
          enabled = true;
          name = "Keycloak-OAuth";
          # Skip the login form; /login?disableAutoLogin=true reaches it.
          auto_login = true;
          allow_sign_up = true;
          use_pkce = true;
          client_id = "grafana";
          client_secret = "$__file{${config.sops.secrets."grafana/oauth_secret".path}}";
          use_refresh_token = true;
          auth_token_refresh = true;
          scopes = "openid email profile offline_access";
          email_attribute_path = "email";
          login_attribute_path = "preferred_username";
          name_attribute_path = "name";
          auth_url = "${kc}/auth";
          token_url = "${kc}/token";
          api_url = "${kc}/userinfo";
          signout_redirect_url = "${kc}/logout?post_logout_redirect_uri=https://grafana.alexmayers.co.za/login";
          allow_assign_grafana_admin = true;
          role_attribute_strict = true;
          role_attribute_path = "contains(roles[*], 'grafana:admin') && 'GrafanaAdmin' || contains(roles, 'grafana:admin') && 'GrafanaAdmin' || contains(roles[*], 'grafana:edit') && 'Editor' || contains(roles, 'grafana:edit') && 'Editor' || contains(roles[*], 'grafana:read') && 'Viewer' || contains(roles, 'grafana:read') && 'Viewer'";
        };
    };
    provision = {
      enable = true;
      datasources.settings = {
        apiVersion = 1;
        # A second copy of Prometheus, left from before this config. It is
        # read-only in the UI; drop this once it is gone.
        deleteDatasources = [
          {
            name = "Prometheus (local)";
            orgId = 1;
          }
        ];
        datasources = [
          {
            name = "Prometheus";
            type = "prometheus";
            url = "http://127.0.0.1:9090";
            uid = "PBFA97CFB590B2093";
            isDefault = true;
            editable = false;
            jsonData.httpMethod = "POST";
          }
          {
            name = "Loki";
            type = "loki";
            url = "http://127.0.0.1:3100";
            editable = false;
            jsonData.maxLines = 1000;
          }
          {
            name = "Alertmanager";
            type = "alertmanager";
            url = "http://127.0.0.1:9093";
            editable = false;
            jsonData.implementation = "prometheus";
          }
        ];
      };
      dashboards.settings = {
        apiVersion = 1;
        providers = [
          {
            name = "Fleet";
            type = "file";
            updateIntervalSeconds = 30;
            options.path = ../observability/dashboards;
            options.foldersFromFilesStructure = true;
          }
        ];
      };
    };
  };
  systemd.services.grafana.after = [ "postgresql.target" ];
  systemd.services.grafana.requires = [ "postgresql.target" ];
  # 654M 7-day peak (2026-12-19).
  systemd.services.grafana.serviceConfig.MemoryHigh = "896M";
  systemd.services.grafana.serviceConfig.MemoryMax = "1120M";

  # ---- Exporters ----
  # blackbox (:9115). The token lets probes past oauth2-proxy.
  sops.templates."blackbox.yml".content = builtins.toJSON {
    modules.http_2xx = {
      prober = "http";
      timeout = "5s";
      http = {
        valid_http_versions = [
          "HTTP/1.1"
          "HTTP/2.0"
        ];
        method = "GET";
        headers.X-Blackbox-Token = secret "oauth2-proxy/blackbox_token";
      };
    };
  };
  systemd.services.blackbox-exporter =
    lib.recursiveUpdate
      (exporter "${pkgs.prometheus-blackbox-exporter}/bin/blackbox_exporter" [
        "--config.file=%d/blackbox.yml"
        "--web.listen-address=:9115"
      ])
      {
        serviceConfig.LoadCredential = "blackbox.yml:${config.sops.templates."blackbox.yml".path}";
        serviceConfig.AmbientCapabilities = [ "CAP_NET_RAW" ];
      };

  # Tailscale API (:9250).
  systemd.services.tailscale-exporter =
    lib.recursiveUpdate
      (exporter "${pkgs.prometheus-tailscale-exporter}/bin/tailscale-exporter" [
        "--listen-address=:9250"
      ])
      {
        serviceConfig.EnvironmentFile = config.sops.secrets."tailscale/exporter_env".path;
      };
}
