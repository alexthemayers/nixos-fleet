# Keycloak, the IdP for every app. Database `keycloak` in this container
# (127.0.0.1: its JDBC driver has no Unix socket).
# HTTP :7777 behind xcloud-caddy; health and metrics on :9000.
# docs/services/keycloak.md
{ config, pkgs, ... }:
{

  services.keycloak = {
    enable = true;
    # Login theme `fleet` (services/keycloak-theme): realm master's login theme.
    themes.fleet = pkgs.runCommand "keycloak-theme-fleet" { } "cp -r ${./keycloak-theme} $out";
    database = {
      type = "postgresql";
      host = "127.0.0.1";
      port = 5432;
      name = "keycloak";
      username = "keycloak";
      useSSL = false;
      createLocally = false;
      passwordFile = config.sops.secrets."postgres/keycloak_password".path;
    };
    settings = {
      hostname = "identity.alexmayers.co.za";
      http-enabled = true;
      http-host = "0.0.0.0";
      http-port = 7777;
      proxy-headers = "xforwarded";
      cache = "local";
      health-enabled = true;
      metrics-enabled = true;
      log-console-output = "json";
    };
  };

  systemd.services.keycloak.after = [ "postgresql.target" ];
  systemd.services.keycloak.requires = [ "postgresql.target" ];
  systemd.services.keycloak.serviceConfig = {
    MemoryHigh = "1024M";
    MemoryMax = "1280M";
    Restart = "on-failure";
    RestartSec = "10s";
  };
}
