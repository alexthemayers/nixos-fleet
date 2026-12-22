# Actual Budget sync server. Data in /var/lib/actual; login is Keycloak only.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  sops.secrets."actualbudget/client_secret" = { };
  sops.templates."actual.env".content = ''
    ACTUAL_OPENID_CLIENT_SECRET=${config.sops.placeholder."actualbudget/client_secret"}
  '';

  services.actual = {
    enable = true;
    settings = {
      port = 5006;
      hostname = "0.0.0.0";
      loginMethod = "openid";
      allowedLoginMethods = [ "openid" ];
      openId = {
        discoveryURL = "https://identity.alexmayers.co.za/realms/master/.well-known/openid-configuration";
        client_id = "actualbudget";
        server_hostname = "https://budget.alexmayers.co.za";
        authMethod = "openid";
      };
    };
  };

  # It reads Keycloak's discovery document once, at start, and never retries.
  # `after` is not enough: when Postgres restarts, Keycloak comes back later.
  # After a minute it starts anyway, with the login settings it stored before.
  systemd.services.actual.after = [ "keycloak.service" ];
  systemd.services.actual.serviceConfig = {
    ExecStartPre = "-${lib.getExe pkgs.curl} -sSf -o /dev/null --max-time 10 --retry 30 --retry-delay 2 --retry-max-time 60 --retry-all-errors ${config.services.actual.settings.openId.discoveryURL}";
    EnvironmentFile = config.sops.templates."actual.env".path;
    MemoryHigh = "176M";
    MemoryMax = "224M";
  };
}
