{
  config,
  pkgs,
  lib,
  ...
}:
let
  app = config.fleet.apps.oauth2-proxy;
in
{
  config = lib.mkIf config.fleet.appOnThisHost.oauth2-proxy {
    # Issuer is Keycloak on the Debian applications guest.
    fleet.waitForHost.oauth2-proxy-keycloak = {
      host = "proxmox";
      port = 7777;
      forServices = [ "oauth2-proxy.service" ];
    };

    sops.secrets."oauth2-proxy/client_secret" = {
      group = "oauth2-proxy";
      owner = "oauth2-proxy";
      restartUnits = [ "oauth2-proxy.service" ];
    };
    sops.secrets."oauth2-proxy/cookie_secret" = {
      group = "oauth2-proxy";
      owner = "oauth2-proxy";
      restartUnits = [ "oauth2-proxy.service" ];
    };
    sops.secrets."redis/oauth2_proxy_password" = {
      restartUnits = [ "oauth2-proxy.service" ];
    };

    # The Redis password must not appear in argv or the store, so it is passed as
    # an environment variable instead of via extraConfig.
    sops.templates."oauth2-proxy.env" = {
      restartUnits = [ "oauth2-proxy.service" ];
      content = ''
        OAUTH2_PROXY_REDIS_PASSWORD=${config.sops.placeholder."redis/oauth2_proxy_password"}
      '';
    };

    # https://oauth2-proxy.github.io/oauth2-proxy/configuration/providers/keycloak_oidc
    # Its 34 MB binary's pages count against the cgroup: at MemoryHigh 16M,
    # 7.15.6 thrashed re-reading them and never listened (2026-12-11).
    systemd.services.oauth2-proxy.serviceConfig.MemoryHigh = "48M";
    systemd.services.oauth2-proxy.serviceConfig.MemoryMax = "64M";
    # OIDC discovery goes through Caddy on this host: start after it. The
    # session store is the local Redis (services/redis.nix).
    systemd.services.oauth2-proxy.after = [
      "caddy.service"
      "redis-oauth2-proxy.service"
    ];
    systemd.services.oauth2-proxy.requires = [ "redis-oauth2-proxy.service" ];

    services.oauth2-proxy = {
      enable = true;
      provider = "oidc";
      clientID = "oauth2-proxy";
      clientSecretFile = "${config.sops.secrets."oauth2-proxy/client_secret".path}";
      keyFile = config.sops.templates."oauth2-proxy.env".path;
      reverseProxy = true;
      # X-Auth-Request-* on /oauth2/auth, for Caddy's copy_headers. Mealie
      # signs in as X-Auth-Request-Preferred-Username.
      setXauthrequest = true;
      trustedProxyIP = [
        "127.0.0.1"
        "::1"
      ];
      redirectURL = "${app.edge.scheme}://${app.edge.domain}/oauth2/callback";

      cookie = {
        domain = ".alexmayers.co.za"; # Enables SSO across subdomains
        secretFile = "${config.sops.secrets."oauth2-proxy/cookie_secret".path}";
        secure = true;
        refresh = "15s";
        expire = "10h"; # Absolute session lifetime matching Keycloak
      };

      extraConfig = {
        oidc-issuer-url = "https://identity.alexmayers.co.za/realms/master";
        code-challenge-method = "S256";
        pass-authorization-header = "true";
        pass-access-token = true;
        set-authorization-header = "true";
        email-domain = "*";
        # Keycloak group-membership mapper on client oauth2-proxy. Claim
        # values are group names (full path off), not grafana client roles.
        oidc-groups-claim = "groups";

        skip-jwt-bearer-tokens = true;
        extra-jwt-issuers = "https://identity.alexmayers.co.za/realms/master=grafana";

        whitelist-domain = ".alexmayers.co.za";

        backend-logout-url = "https://identity.alexmayers.co.za/realms/master/protocol/openid-connect/logout?client_id=oauth2-proxy&post_logout_redirect_uri=${app.edge.scheme}://${app.edge.domain}/oauth2/sign_in";

        session-store-type = "redis";
        redis-connection-url = "redis://127.0.0.1:6379";

        metrics-address = "0.0.0.0:44180";

        standard-logging-format = ''{"timestamp":"{{.Timestamp}}","file":"{{.File}}","msg":"{{.Message}}"}'';
        auth-logging-format = ''{"client":"{{.Client}}","request_id":"{{.RequestID}}","user":"{{.Username}}","timestamp":"{{.Timestamp}}","status":"{{.Status}}","msg":"{{.Message}}"}'';
        request-logging-format = ''{"client":"{{.Client}}","request_id":"{{.RequestID}}","user":"{{.Username}}","timestamp":"{{.Timestamp}}","host":"{{.Host}}","method":"{{.RequestMethod}}","upstream":"{{.Upstream}}","uri":"{{.RequestURI}}","proto":"{{.Protocol}}","agent":"{{.UserAgent}}","status":{{.StatusCode}},"size":{{.ResponseSize}},"duration":"{{.RequestDuration}}"}'';
      };
    };

    networking.firewall.interfaces."tailscale0".allowedTCPPorts = [
      44180 # oauth2-proxy metrics
    ];
  };
}
