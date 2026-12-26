{
  config,
  pkgs,
  lib,
  ...
}:
let
  securityHeaders = ''
    header {
      Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"
      X-Content-Type-Options "nosniff"
      X-Frame-Options "SAMEORIGIN"
      Referrer-Policy "strict-origin-when-cross-origin"
      Content-Security-Policy "default-src 'self' https: wss: data: blob: 'unsafe-inline' 'unsafe-eval'; frame-ancestors 'self';"
      Permissions-Policy "geolocation=(), microphone=(), camera=()"
      -Server
    }
  '';

  looseSecurityHeaders = ''
    header {
      Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"
      -Server
    }
  '';

  commonLog = ''
    log {
      format filter {
        wrap json
        # Caddy already hides Authorization and Cookie. These carry the
        # GitLab runner token, CI job tokens, Jellyfin, *arr, SABnzbd and
        # Immich API keys, ntfy's login (?auth=), Vaultwarden and Immich
        # share links. Vector redacts too (config/vector/).
        fields {
          request>headers>X-Blackbox-Token delete
          request>headers>Runner-Token delete
          request>headers>Job-Token delete
          request>headers>Private-Token delete
          request>headers>X-Api-Key delete
          request>headers>X-Actual-Token delete
          request>uri query {
            replace ApiKey REDACTED
            replace apiKey REDACTED
            replace api_key REDACTED
            replace apikey REDACTED
            replace auth REDACTED
            replace access_token REDACTED
            replace key REDACTED
          }
        }
      }
    }
  '';
  forwardAuth =
    e: groups:
    let
      # Encode each name, then join with a raw comma. oauth2-proxy splits
      # allowed_groups on comma after decoding the query.
      allowed =
        if groups == [ ] then "" else "?allowed_groups=${lib.concatMapStringsSep "," lib.escapeURL groups}";
    in
    ''
      # copy_headers already drops client-sent identity headers on requests
      # it authenticates; the blackbox bypass skips it, so drop them here
      # (request_header runs after forward_auth). Mealie trusts these.
      @blackbox header X-Blackbox-Token *
      request_header @blackbox -X-Auth-Request-User
      request_header @blackbox -X-Auth-Request-Email
      request_header @blackbox -X-Auth-Request-Preferred-Username

      # 1. Match everything EXCEPT the OAuth2 endpoints and the Blackbox bypass header
      @requireAuth {
        not path /oauth2/*
        not header X-Blackbox-Token "{$BLACKBOX_TOKEN}"
        ${lib.optionalString (e.publicPaths != [ ]) ''
          not {
            path ${lib.concatStringsSep " " e.publicPaths}
            not header Sec-Fetch-Mode navigate
          }
        ''}
        ${lib.optionalString (e.bearerPaths != [ ]) ''
          not {
            path ${lib.concatStringsSep " " e.bearerPaths}
            header_regexp Authorization (?i)^Bearer[[:space:]]+\S+
          }
        ''}
      }

      # 2. Apply forward_auth ONLY to those matched routes
      forward_auth @requireAuth 127.0.0.1:4180 {
        uri /oauth2/auth${allowed}
        
        # Extract headers provided by oauth2-proxy and pass them to the backend
        copy_headers X-Auth-Request-User X-Auth-Request-Email X-Auth-Request-Preferred-Username
        
        # Catch the headless 401 from OAuth2-Proxy and trigger the Keycloak redirect
        @error status 401
        handle_response @error {
          redir * https://auth.alexmayers.co.za/oauth2/start?rd=https://{host}{uri}
        }
      }

      # 3. Route the callback and auth endpoints directly to oauth2-proxy
      reverse_proxy /oauth2/* 127.0.0.1:4180
    '';
  hybridForwardAuth = ''
    # 1. Handle API Traffic (Headless -> No Redirect)
    @apiAuth {
      path /api/*
      not path /oauth2/*
      not header X-Blackbox-Token "{$BLACKBOX_TOKEN}"
    }
    forward_auth @apiAuth 127.0.0.1:4180 {
      uri /oauth2/auth
      copy_headers X-Auth-Request-User X-Auth-Request-Email X-Auth-Request-Preferred-Username
    }

    # 2. Handle UI Traffic (Browser -> Redirect to Keycloak)
    @uiAuth {
      not path /api/* /oauth2/*
      not header X-Blackbox-Token "{$BLACKBOX_TOKEN}"
    }
    forward_auth @uiAuth 127.0.0.1:4180 {
      uri /oauth2/auth
      copy_headers X-Auth-Request-User X-Auth-Request-Email X-Auth-Request-Preferred-Username
      
      @error status 401
      handle_response @error {
        redir * https://auth.alexmayers.co.za/oauth2/start?rd=https://{host}{uri}
      }
    }

    # 3. Route oauth2-proxy internals
    reverse_proxy /oauth2/* 127.0.0.1:4180
  '';

  # Same as hybridForwardAuth, but Authorization: Bearer on /api/* skips
  # oauth2-proxy so the upstream (Grafana) can authenticate a service-account
  # token. Strip client identity headers so they cannot forge auth.proxy.
  hybridForwardAuthApiBearerBypass = ''
    # 1. Handle API Traffic (Headless -> No Redirect)
    @apiAuth {
      path /api/*
      not path /oauth2/*
      not header X-Blackbox-Token "{$BLACKBOX_TOKEN}"
      not header_regexp Authorization (?i)^Bearer[[:space:]]+\S+
    }
    forward_auth @apiAuth 127.0.0.1:4180 {
      uri /oauth2/auth
      copy_headers X-Auth-Request-User X-Auth-Request-Email X-Auth-Request-Preferred-Username
    }

    # 2. Handle UI Traffic (Browser -> Redirect to Keycloak)
    @uiAuth {
      not path /api/* /oauth2/*
      not header X-Blackbox-Token "{$BLACKBOX_TOKEN}"
    }
    forward_auth @uiAuth 127.0.0.1:4180 {
      uri /oauth2/auth
      copy_headers X-Auth-Request-User X-Auth-Request-Email X-Auth-Request-Preferred-Username
      
      @error status 401
      handle_response @error {
        redir * https://auth.alexmayers.co.za/oauth2/start?rd=https://{host}{uri}
      }
    }

    # 3. Route oauth2-proxy internals
    reverse_proxy /oauth2/* 127.0.0.1:4180

    # 4. Drop client-supplied identity headers on the Bearer API path
    @apiBearer {
      path /api/*
      header_regexp Authorization (?i)^Bearer[[:space:]]+\S+
    }
    request_header @apiBearer -X-Auth-Request-User
    request_header @apiBearer -X-Auth-Request-Email
    request_header @apiBearer -X-Auth-Request-Preferred-Username
    request_header @apiBearer -X-WEBAUTH-USER
  '';

  rateLimitConfig = name: { events, window }: ''
    rate_limit {
      zone limit_${name} {
        key {remote_host}
        events ${toString events}
        window ${window}
        match {
          not remote_ip 100.64.0.0/10 127.0.0.1 ::1
        }
      }
      log_key
    }
  '';

  rateLimitStandard =
    name:
    rateLimitConfig name {
      events = 500;
      window = "1m";
    };
  rateLimitHeavy =
    name:
    rateLimitConfig name {
      events = 1000;
      window = "1m";
    };
  rateLimitUltraHeavy =
    name:
    rateLimitConfig name {
      events = 2000;
      window = "1m";
    };

  rateLimitVaultwarden = ''
    rate_limit {
      zone limit_vaultwarden_auth {
        key {remote_host}
        events 100
        window 1m
        match {
          not remote_ip 100.64.0.0/10 127.0.0.1 ::1
          path /identity/connect/token
        }
      }
      zone limit_vaultwarden_standard {
        key {remote_host}
        events 1000
        window 1m
        match {
          not remote_ip 100.64.0.0/10 127.0.0.1 ::1
        }
      }
      log_key
    }
  '';

  rateLimitFor =
    name: preset:
    if preset == "vaultwarden" then
      rateLimitVaultwarden
    else
      {
        standard = rateLimitStandard name;
        heavy = rateLimitHeavy name;
        ultraHeavy = rateLimitUltraHeavy name;
      }
      .${preset};

  mkAppProxy =
    app:
    let
      e = app.edge;
      # Apps in the proxmox container are dialled through its compressing
      # Caddy, on the app's port + 10000 (services/compress-proxy.nix).
      dest =
        if e.upstream == "loopback" then
          "127.0.0.1:${toString app.port}"
        else if e.upstreamTls then
          "https://${app.host}:${toString app.port}"
        else if app.host == "proxmox" then
          "proxmox:${toString (app.port + 10000)}"
        else
          "${app.host}:${toString app.port}";
      transport = e.dialTimeout != null || e.tlsInsecure;
      inner = lib.removeSuffix "\n" (
        lib.concatStrings [
          (lib.optionalString (e.flushInterval != null) "flush_interval ${e.flushInterval}\n")
          (lib.optionalString (e.lbTryDuration != null) "lb_try_duration ${e.lbTryDuration}\n")
          (lib.optionalString (e.lbTryInterval != null) "lb_try_interval ${e.lbTryInterval}\n")
          (lib.optionalString (e.healthUri != null) "health_uri ${e.healthUri}\n")
          (lib.optionalString (e.healthPort != null) "health_port ${toString e.healthPort}\n")
          (lib.optionalString (e.healthInterval != null) "health_interval ${e.healthInterval}\n")
          (lib.optionalString (e.healthTimeout != null) "health_timeout ${e.healthTimeout}\n")
          (lib.optionalString (e.healthStatus != null) "health_status ${e.healthStatus}\n")
          (lib.optionalString (e.failDuration != null) "fail_duration ${e.failDuration}\n")
          (lib.optionalString (e.maxFails != null) "max_fails ${toString e.maxFails}\n")
          (lib.optionalString (e.unhealthyStatus != null) "unhealthy_status ${e.unhealthyStatus}\n")
          (lib.optionalString transport ''
            transport http {
              ${lib.optionalString (e.dialTimeout != null) "dial_timeout ${e.dialTimeout}"}
              ${lib.optionalString e.tlsInsecure "tls_insecure_skip_verify"}
            }
          '')
        ]
      );
    in
    if inner == "" then
      "reverse_proxy ${dest}"
    else
      ''
        reverse_proxy ${dest} {
          ${inner}
        }
      '';

  mkEdgeVhost =
    name: app:
    let
      e = app.edge;
      zone = if e.rateLimitZone != null then e.rateLimitZone else name;
      proxy = mkAppProxy app;
      groupsFor = levels: map (l: "${name} ${l}") levels;
      # After forwardAuth lets readers in: writes need editor, and writes to
      # adminPaths need admin. oauth2-proxy answers 403 to anyone else.
      levelsBlock = ''
        @write {
          not method GET HEAD
          not path /oauth2/* ${lib.concatStringsSep " " e.levels.readerPaths}
          not header X-Blackbox-Token "{$BLACKBOX_TOKEN}"
        }
        forward_auth @write 127.0.0.1:4180 {
          uri /oauth2/auth?allowed_groups=${
            lib.concatMapStringsSep "," lib.escapeURL (groupsFor [
              "editor"
              "admin"
            ])
          }
        }
        @adminWrite {
          not method GET HEAD
          path ${lib.concatStringsSep " " e.levels.adminPaths}
          not header X-Blackbox-Token "{$BLACKBOX_TOKEN}"
        }
        forward_auth @adminWrite 127.0.0.1:4180 {
          uri /oauth2/auth?allowed_groups=${lib.escapeURL "${name} admin"}
        }
      '';
      authBlock =
        if e.auth == "forward" && e.levels != null then
          forwardAuth e (groupsFor [
            "reader"
            "editor"
            "admin"
          ])
          + levelsBlock
        else if e.auth == "forward" then
          forwardAuth e e.allowedGroups
        else if e.auth == "hybrid" && e.apiBearerBypass then
          hybridForwardAuthApiBearerBypass
        else if e.auth == "hybrid" then
          hybridForwardAuth
        else
          "";
      rateBlock = lib.optionalString (e.rateLimit != null) (rateLimitFor zone e.rateLimit);
      # A handle, not a bare abort: Caddy runs `handle` before `abort`.
      adminBlock = lib.optionalString (e.adminCidrPath != null) ''
        @adminCidr {
          path ${e.adminCidrPath}
          not remote_ip 100.64.0.0/10
        }
        handle @adminCidr {
          abort
        }
      '';
      headers = if e.securityHeaders == "loose" then looseSecurityHeaders else securityHeaders;
      redirBlock = lib.concatStrings (lib.mapAttrsToList (from: to: "redir ${from} ${to}\n") e.redirects);
    in
    {
      name = "${e.scheme}://${e.domain}";
      value = {
        # commonLog is the only log. NixOS's default adds a second one, a file
        # per vhost in /var/log/caddy that skips commonLog's redaction.
        logFormat = null;
        # encode compresses text for the client; binary types (video,
        # images, registry blobs) and responses already compressed upstream
        # pass through untouched.
        extraConfig = ''
          ${rateBlock}
          ${authBlock}
          ${adminBlock}
          ${redirBlock}
          encode zstd gzip

          ${proxy}

          ${commonLog}
          ${headers}
        '';
      };
    };

  registryVhosts = lib.listToAttrs (
    lib.mapAttrsToList mkEdgeVhost (lib.filterAttrs (_: app: app.edge != null) config.fleet.apps)
  );

in
{
  config = lib.mkIf config.fleet.appOnThisHost.caddy {
    sops.secrets."oauth2-proxy/blackbox_token" = { };

    # BLACKBOX_TOKEN arrives as an EnvironmentFile, and environment variables are
    # only read at process start, so a rotated token needs a restart rather than a
    # config reload. Without restartUnits the new value sits on disk unused.
    sops.templates."caddy-env" = {
      restartUnits = [ "caddy.service" ];
      content = ''
        BLACKBOX_TOKEN="${config.sops.placeholder."oauth2-proxy/blackbox_token"}"
      '';
      owner = "caddy";
      group = "caddy";
    };

    systemd.services.caddy.serviceConfig.EnvironmentFile = [ config.sops.templates."caddy-env".path ];
    systemd.services.caddy.wants = [ "network-online.target" ];
    # For a 1 GiB VM: 169M its own at most (2026-12-10); the rest of its 320M
    # peak was page cache, which it can give back.
    systemd.services.caddy.serviceConfig.MemoryHigh = "240M";
    systemd.services.caddy.serviceConfig.MemoryMax = "300M";
    # Longer than grace_period below: at the default 5 s systemd killed Caddy
    # on every stop with a connection open (2026-12-26).
    systemd.services.caddy.serviceConfig.TimeoutStopSec = lib.mkForce "20s";
    systemd.services.caddy.after = [
      "network-online.target"
      "tailscaled.service"
    ];

    networking.firewall.allowedTCPPorts = [
      80
      443
    ];
    networking.firewall.allowedUDPPorts = [
      443 # quic
    ];
    # Admin API stays on loopback (unauthenticated). Metrics are a separate HTTP
    # site on :2019, scraped over the tailnet (see the :2019 vhost below).
    networking.firewall.interfaces."tailscale0" = {
      allowedTCPPorts = [ 2019 ];
    };

    services.caddy = {
      enable = true;
      package = import ../config/caddy-package.nix { inherit pkgs; };
      email = "a.mayers102@gmail.com";
      globalConfig = ''
        order rate_limit before basicauth
        # The default waits for open connections forever.
        grace_period 10s
        admin 127.0.0.1:2020 {
          origins 127.0.0.1:2020 localhost:2020
        }
        servers {
          timeouts {
            # Registry layer uploads share :443 with every other vhost.
            # A short read_body closes the connection while the layer is
            # still being sent.
            read_body 1h
            read_header 5s
          }
        }
        metrics {
          per_host
        }
      '';

      virtualHosts = {
        "http://:2019" = {
          logFormat = null; # no file of every Prometheus scrape
          extraConfig = ''
            metrics
          '';
        };
      }
      // registryVhosts;
    };
  };
}
