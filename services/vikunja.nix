# Vikunja (tasks). Database on xcloud-postgres through PgBouncer; Redis on
# xcloud-postgres:6380. Files in /var/lib/vikunja/files.
{ config, ... }:
{
  sops.secrets."postgres/vikunja_password" = { };
  sops.secrets."vikunja/jwt_secret" = { };
  sops.secrets."vikunja/client_secret" = { };
  sops.secrets."redis/vikunja_password" = { };
  sops.templates."vikunja.env".content = ''
    VIKUNJA_DATABASE_PASSWORD=${config.sops.placeholder."postgres/vikunja_password"}
    VIKUNJA_SERVICE_SECRET=${config.sops.placeholder."vikunja/jwt_secret"}
    VIKUNJA_REDIS_PASSWORD=${config.sops.placeholder."redis/vikunja_password"}
    VIKUNJA_AUTH_OPENID_PROVIDERS_KEYCLOAK_CLIENTSECRET=${
      config.sops.placeholder."vikunja/client_secret"
    }
  '';

  services.vikunja = {
    enable = true;
    port = 3456;
    frontendScheme = "https";
    frontendHostname = "tasks.alexmayers.co.za";
    environmentFiles = [ config.sops.templates."vikunja.env".path ];
    database = {
      type = "postgres";
      host = "xcloud-postgres:5432";
      user = "vikunja";
      database = "vikunja";
    };
    settings = {
      service.enableregistration = false;
      # PgBouncer gives Vikunja a session pool of 3. More open connections
      # queue a fourth client until PgBouncer cuts it and Vikunja exits.
      database.maxopenconnections = 3;
      database.maxidleconnections = 3;
      redis = {
        enabled = true;
        host = "xcloud-postgres:6380";
      };
      auth.openid = {
        enabled = true;
        providers.keycloak = {
          name = "Keycloak";
          authurl = "https://identity.alexmayers.co.za/realms/master";
          logouturl = "https://identity.alexmayers.co.za/realms/master/protocol/openid-connect/logout";
          clientid = "vikunja";
        };
      };
      metrics.enabled = true;
    };
  };

  fleet.waitFor.postgres.vikunja.forServices = [ "vikunja.service" ];
  systemd.services.vikunja.serviceConfig = {
    MemoryHigh = "160M";
    MemoryMax = "208M";
    # waitFor only sees the port: while Postgres restarted, pgbouncer refused
    # logins and the default 100ms retries hit the start limit (2026-12-08).
    RestartSec = "5s";
  };
}
