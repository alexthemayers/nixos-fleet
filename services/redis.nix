# Redis for oauth2-proxy's sessions, on loopback beside it (xcloud-caddy).
# Prometheus scrapes its exporter over the tailnet (:9121).
{
  config,
  pkgs,
  lib,
  ...
}:
{
  config = lib.mkIf config.fleet.appOnThisHost.redis {
    # Read by the redis ExecStartPre, which runs as root ("+" prefix upstream).
    sops.secrets."redis/oauth2_proxy_password".restartUnits = [ "redis-oauth2-proxy.service" ];

    # oauth2-proxy keeps its sessions here: without it every forward-auth
    # site refuses everyone.
    systemd.services.redis-oauth2-proxy.serviceConfig.Restart = "on-failure";
    services.redis.servers.oauth2-proxy = {
      enable = true;
      bind = "127.0.0.1";
      port = 6379;
      requirePassFile = config.sops.secrets."redis/oauth2_proxy_password".path;
      settings = {
        maxmemory = "16mb";
        "maxmemory-policy" = "allkeys-lru";
      };
    };

    users.users.redis-exporter = {
      isSystemUser = true;
      group = "redis-exporter";
    };
    users.groups.redis-exporter = { };
    sops.templates."redis-exporter.env" = {
      owner = "redis-exporter";
      restartUnits = [ "prometheus-redis-exporter.service" ];
      content = ''
        REDIS_ADDR=redis://127.0.0.1:6379
        REDIS_PASSWORD=${config.sops.placeholder."redis/oauth2_proxy_password"}
      '';
    };
    systemd.services.prometheus-redis-exporter = {
      description = "Prometheus redis exporter (oauth2-proxy)";
      wantedBy = [ "multi-user.target" ];
      after = [ "redis-oauth2-proxy.service" ];
      serviceConfig = {
        User = "redis-exporter";
        Group = "redis-exporter";
        EnvironmentFile = config.sops.templates."redis-exporter.env".path;
        ExecStart = "${lib.getExe pkgs.prometheus-redis-exporter} --web.listen-address 0.0.0.0:9121";
        Restart = "always";
        RestartSec = "10s";
        MemoryMax = "32M";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
    networking.firewall.interfaces."tailscale0".allowedTCPPorts = [ 9121 ];
  };
}
