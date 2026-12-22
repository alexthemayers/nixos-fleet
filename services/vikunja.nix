# Vikunja (tasks). Database in this container (socket, peer auth); no Redis,
# which Vikunja needs only for several instances. Files in
# /var/lib/vikunja/files.
{ config, ... }:
{
  sops.secrets."vikunja/jwt_secret" = { };
  sops.secrets."vikunja/client_secret" = { };
  sops.templates."vikunja.env".content = ''
    VIKUNJA_SERVICE_SECRET=${config.sops.placeholder."vikunja/jwt_secret"}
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
      host = "/run/postgresql";
      user = "vikunja";
      database = "vikunja";
    };
    settings = {
      service.enableregistration = false;
      # Off so the login page goes straight to Keycloak (the frontend only
      # auto-redirects with one OIDC provider and no local/LDAP login).
      auth.local.enabled = false;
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
      # Only failed requests: 96% of its log was health checks and scrapes.
      # The edge logs the rest.
      log.httplevel = "WARNING";
    };
  };

  systemd.services.vikunja.after = [ "postgresql.target" ];
  systemd.services.vikunja.requires = [ "postgresql.target" ];
  systemd.services.vikunja.serviceConfig = {
    MemoryHigh = "160M";
    MemoryMax = "208M";
  };
}
