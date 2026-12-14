# Mealie (recipes, meal plans). Database mealie in this container (socket,
# peer auth, made by the module); images in /var/lib/private/mealie
# (DynamicUser). Login is Keycloak only: docs/services/mealie.md.
{ config, ... }:
{
  sops.secrets."mealie/client_secret" = { };
  sops.templates."mealie.env".content = ''
    OIDC_CLIENT_SECRET=${config.sops.placeholder."mealie/client_secret"}
  '';

  services.mealie = {
    enable = true;
    port = 9925;
    # Only compress-proxy may reach it: it trusts the edge's identity header.
    listenAddress = "127.0.0.1";
    database.createLocally = true;
    credentialsFile = config.sops.templates."mealie.env".path;
    settings = {
      BASE_URL = "https://mealie.alexmayers.co.za";
      TZ = "Africa/Johannesburg";
      ALLOW_SIGNUP = false;
      ALLOW_PASSWORD_LOGIN = false;
      OIDC_AUTH_ENABLED = true;
      OIDC_CONFIGURATION_URL = "https://identity.alexmayers.co.za/realms/master/.well-known/openid-configuration";
      OIDC_CLIENT_ID = "mealie";
      OIDC_PROVIDER_NAME = "Keycloak";
      # The edge's oauth2-proxy login is the login: /login signs in as the
      # forwarded Keycloak username (stripped unless it came from the edge,
      # services/compress-proxy.nix). Keycloak OIDC is the button for a
      # first login, which makes the account; no auto-redirect, so it
      # doesn't race the header sign-in.
      REVERSE_PROXY_AUTH_ENABLED = true;
      REVERSE_PROXY_AUTH_HEADER = "X-Auth-Request-Preferred-Username";
      OIDC_REMEMBER_ME = true;
      # Keycloak has no "groups" scope; the client's group-membership mapper
      # (full path off) fills the groups claim.
      OIDC_SCOPES_OVERRIDE = "openid profile email";
      OIDC_USER_GROUP = "mealie user";
      OIDC_ADMIN_GROUP = "mealie admin";
    };
  };

  systemd.services.mealie.serviceConfig = {
    Restart = "on-failure";
    MemoryHigh = "512M";
    MemoryMax = "640M";
  };
}
