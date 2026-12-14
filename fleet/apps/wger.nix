{
  host = "proxmox";
  port = 8099;
  database = "postgres:wger";
  module = "services/wger.nix";
  unit = "podman-wger";
  edge = {
    domain = "fitness.alexmayers.co.za";
    rateLimitZone = "fitness";
    # The mobile app's PowerSync stream (/ps/) must not be buffered.
    flushInterval = "-1";
    # Nothing from wger before a Keycloak login, except what the phone app
    # fetches without a browser: its API and sync with its own token, the
    # version checks it makes before login, images (no auth header), and the
    # token refresh that redeems the browser handoff (token in the body).
    auth = "forward";
    allowedGroups = [ "wger user" ];
    bearerPaths = [
      "/api/*"
      "/ps/*"
    ];
    publicPaths = [
      "/api/v2/version/"
      "/api/v2/min-app-version/"
      "/allauth/app/v1/tokens/refresh"
      "/media/*"
      "/static/*"
    ];
    # wger's own login goes straight to Keycloak: no password form.
    redirects."/user/login" = "/account/oidc/keycloak/login/?{query}";
  };
  probe = {
    public = true;
    path = "/api/v2/version/";
  };
}
