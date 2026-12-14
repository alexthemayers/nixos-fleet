{
  config,
  lib,
  ...
}:
let
  cfg = config.fleet.apps;
  appsDir = ../fleet/apps;
  appFiles = lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".nix" n) (
    builtins.readDir appsDir
  );

  edgeType = lib.types.submodule {
    options = {
      domain = lib.mkOption {
        type = lib.types.str;
        description = "Public hostname, without scheme.";
      };
      scheme = lib.mkOption {
        type = lib.types.enum [
          "http"
          "https"
        ];
        default = "https";
        description = "Public URL scheme (the vhost listeners).";
      };
      listenerHost = lib.mkOption {
        type = lib.types.str;
        default = "xcloud-caddy";
        description = "Host that terminates TLS for this vhost.";
      };
      rateLimit = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.enum [
            "standard"
            "heavy"
            "ultraHeavy"
            "vaultwarden"
          ]
        );
        default = "standard";
        description = "Caddy rate-limit preset, or null for none.";
      };
      rateLimitZone = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Caddy rate_limit zone name. Null uses the registry attr name.";
      };
      upstream = lib.mkOption {
        type = lib.types.enum [
          "remote"
          "loopback"
        ];
        default = "remote";
        description = "remote uses host:port; loopback uses 127.0.0.1:port.";
      };
      upstreamTls = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Dial the backend with https://.";
      };
      tlsInsecure = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Caddy tls_insecure_skip_verify on the upstream transport.";
      };
      auth = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.enum [
            "forward"
            "hybrid"
          ]
        );
        default = null;
        description = "oauth2-proxy on this vhost, or null for none.";
      };
      allowedGroups = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = ''
          Keycloak group names sent as allowed_groups on this vhost's
          /oauth2/auth request. Empty means any session oauth2-proxy
          accepts. Applied only when auth is forward.
        '';
      };
      levels = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              readerPaths = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                description = "Non-GET paths readers may still call (live updates).";
              };
              adminPaths = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                description = "Non-GET paths only admins may call (settings, system).";
              };
            };
          }
        );
        default = null;
        description = ''
          For an app with no roles of its own: groups "<app> reader|editor|admin"
          enforced here. Readers get GET/HEAD, editors every method, admins
          also adminPaths. Replaces allowedGroups; needs auth forward.
        '';
      };
      apiBearerBypass = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          When auth is hybrid, skip oauth2-proxy for Authorization: Bearer
          on /api/* so the upstream (Grafana) can authenticate the token.
        '';
      };
      publicPaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = ''
          With auth forward: path patterns that skip oauth2-proxy, except
          when a browser opens one as a page (Sec-Fetch-Mode: navigate).
        '';
      };
      bearerPaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = ''
          With auth forward: path patterns that skip oauth2-proxy when the
          request carries Authorization: Bearer, for an upstream that checks
          its own tokens (a phone app). The upstream must not trust
          X-Auth-Request-* headers: on these paths the client sets them.
        '';
      };
      redirects = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        description = "Path to path redirects at the edge (Caddy redir).";
      };
      adminCidrPath = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Abort this path unless the client is in 100.64.0.0/10.";
      };
      securityHeaders = lib.mkOption {
        type = lib.types.enum [
          "strict"
          "loose"
        ];
        default = "strict";
        description = "strict is the usual HSTS set; loose is HSTS plus -Server only.";
      };
      flushInterval = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Caddy reverse_proxy flush_interval, or null to omit.";
      };
      dialTimeout = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Caddy HTTP transport dial_timeout, or null to omit.";
      };
      lbTryDuration = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      lbTryInterval = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      healthUri = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      healthPort = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
      };
      healthInterval = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      healthTimeout = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      healthStatus = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      failDuration = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
      maxFails = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
      };
      unhealthyStatus = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
    };
  };

  probeType = lib.types.submodule {
    options = {
      public = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Add this app's public URL to blackbox_http.";
      };
      internal = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Add http://host:port to blackbox_http_internal.";
      };
      path = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Path on the public URL for the blackbox probe. Empty keeps the bare origin.";
      };
    };
  };
in
{
  options.fleet.apps = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            host = lib.mkOption {
              type = lib.types.str;
              description = "Inventory hostname that runs the process.";
            };
            port = lib.mkOption {
              type = lib.types.port;
              description = "Process listen port on the tailnet.";
            };
            database = lib.mkOption {
              type = lib.types.strMatching ".+";
              description = ''
                Required. "postgres:<db>" for database <db> in the shared
                Postgres on `host`, or why the app has none there ("none",
                "SQLite only", ...). Every app that supports Postgres uses
                it (docs/decisions.md).
              '';
            };
            unit = lib.mkOption {
              type = lib.types.str;
              default = name;
              description = "systemd unit name without .service.";
            };
            module = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = ''
                Repo-relative NixOS module path. flake.nix imports it on
                `host` and `extraHosts` only (config/fleet-app-imports.nix).
                Null means no NixOS module.
              '';
            };
            extraHosts = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Extra inventory hosts that also import this module.";
            };
            dashboard = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Grafana dashboard under observability/dashboards/, e.g. Apps/gitlab.json.";
            };
            edge = lib.mkOption {
              type = lib.types.nullOr edgeType;
              default = null;
              description = "Public Caddy HTTP vhost. Null means no HTTPS vhost.";
            };
            probe = lib.mkOption {
              type = probeType;
              default = { };
              description = "Blackbox coverage for this app.";
            };
          };
        }
      )
    );
    default = { };
    description = ''
      Cross-host application registry. Pure data: host, port, public URL,
      probe, module path. Evaluated on every machine so Caddy on
      xcloud-caddy and the app module on the serving VM cannot drift.
      Drop a file in fleet/apps/; it is imported by filename. flake.nix
      imports `module` on `host` plus `extraHosts`.
    '';
  };

  options.fleet.appOnThisHost = lib.mkOption {
    type = lib.types.attrsOf lib.types.bool;
    internal = true;
    readOnly = true;
    description = "Whether this host is fleet.apps.<name>.host or extraHosts.";
  };

  options.fleet.alwaysRestart = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "systemd unit names without .service that always restart.";
  };

  config = {
    fleet.apps = lib.mapAttrs' (
      file: _: lib.nameValuePair (lib.removeSuffix ".nix" file) (import (appsDir + "/${file}"))
    ) appFiles;

    fleet.appOnThisHost = lib.mapAttrs (
      _: app: config.networking.hostName == app.host || lib.elem config.networking.hostName app.extraHosts
    ) cfg;

    systemd.services = lib.genAttrs config.fleet.alwaysRestart (_name: {
      startLimitIntervalSec = 0;
      serviceConfig = {
        Restart = lib.mkOverride 10 "always";
        RestartSec = lib.mkOverride 10 "10s";
      };
    });

    assertions =
      let
        apps = lib.attrValues cfg;
        unknownHosts = lib.filter (a: !(lib.elem a.host config.fleet.inventory.hosts)) apps;
        publicWithoutEdge = lib.filter (a: a.probe.public && a.edge == null) apps;
        unknownListeners = lib.filter (
          a: a.edge != null && !(lib.elem a.edge.listenerHost config.fleet.inventory.hosts)
        ) apps;
        dupVhosts = lib.filterAttrs (_: group: builtins.length group > 1) (
          lib.groupBy (a: "${a.edge.scheme}://${a.edge.domain}") (lib.filter (a: a.edge != null) apps)
        );
        unknownExtra = lib.concatMap (
          a: lib.filter (h: !(lib.elem h config.fleet.inventory.hosts)) a.extraHosts
        ) apps;
        repo = ../.;
        named = lib.mapAttrsToList (n: a: a // { name = n; }) cfg;
        missingModules = lib.filter (
          a: a.module != null && !(builtins.pathExists (repo + "/${a.module}"))
        ) named;
        dashboardRoot = repo + "/observability/dashboards";
        dashboardExists = name: builtins.pathExists (dashboardRoot + "/${name}");
        missingDashboards = lib.filter (a: a.dashboard != null && !(dashboardExists a.dashboard)) named;
        wrongListener = lib.filter (a: a.edge != null && a.edge.listenerHost != "xcloud-caddy") named;
        keycloakAuth = cfg.keycloak.edge != null && cfg.keycloak.edge.auth != null;
        bearerBypassWithoutHybrid = lib.filter (
          a: a.edge != null && a.edge.apiBearerBypass && a.edge.auth != "hybrid"
        ) named;
        groupsNotOnForward = lib.filter (
          a:
          a.edge != null && (a.edge.allowedGroups != [ ] || a.edge.levels != null) && a.edge.auth != "forward"
        ) named;
        badGroupNames = lib.concatMap (
          a:
          if a.edge == null then
            [ ]
          else
            map (g: "${a.name}:${g}") (
              lib.filter (g: builtins.match "[A-Za-z0-9][A-Za-z0-9 ._-]*" g == null) a.edge.allowedGroups
            )
        ) named;
        # Apps on this host that say "postgres:<db>" but whose database the
        # shared Postgres here does not create.
        missingDatabases = lib.filter (
          a:
          a.host == config.networking.hostName
          && lib.hasPrefix "postgres:" a.database
          && !(lib.elem (lib.removePrefix "postgres:" a.database) config.services.postgresql.ensureDatabases)
        ) named;
        prometheusEdge = cfg.prometheus.edge;
        prometheusUngated =
          prometheusEdge != null && (prometheusEdge.auth != "forward" || prometheusEdge.allowedGroups == [ ]);
      in
      [
        {
          assertion = unknownHosts == [ ];
          message = ''
            fleet.apps host not in fleet.inventory.hosts:
            ${lib.concatMapStringsSep ", " (a: a.host) unknownHosts}
          '';
        }
        {
          assertion = publicWithoutEdge == [ ];
          message = "fleet.apps probe.public requires edge != null";
        }
        {
          assertion = unknownListeners == [ ];
          message = ''
            fleet.apps edge.listenerHost not in fleet.inventory.hosts:
            ${lib.concatMapStringsSep ", " (a: a.edge.listenerHost) unknownListeners}
          '';
        }
        {
          assertion = dupVhosts == { };
          message = ''
            fleet.apps duplicate edge vhosts:
            ${lib.concatStringsSep ", " (lib.attrNames dupVhosts)}
          '';
        }
        {
          assertion = unknownExtra == [ ];
          message = ''
            fleet.apps extraHosts not in fleet.inventory.hosts:
            ${lib.concatStringsSep ", " unknownExtra}
          '';
        }
        {
          assertion = missingModules == [ ];
          message = ''
            fleet.apps module path does not exist:
            ${lib.concatMapStringsSep ", " (a: "${a.name} -> ${a.module}") missingModules}
          '';
        }
        {
          assertion = missingDashboards == [ ];
          message = ''
            fleet.apps dashboard file is missing under observability/dashboards/:
            ${lib.concatMapStringsSep ", " (a: "${a.name} -> ${a.dashboard}") missingDashboards}
          '';
        }
        {
          assertion = wrongListener == [ ];
          message = ''
            Edge TLS terminates on xcloud-caddy only (docs/decisions.md):
            ${lib.concatMapStringsSep ", " (a: "${a.name} listenerHost=${a.edge.listenerHost}") wrongListener}
          '';
        }
        {
          assertion = !keycloakAuth;
          message = "Keycloak is the IdP; fleet.apps.keycloak.edge.auth must stay null (docs/decisions.md)";
        }
        {
          assertion = bearerBypassWithoutHybrid == [ ];
          message = ''
            fleet.apps edge.apiBearerBypass requires edge.auth = "hybrid":
            ${lib.concatMapStringsSep ", " (a: a.name) bearerBypassWithoutHybrid}
          '';
        }
        {
          assertion = groupsNotOnForward == [ ];
          message = ''
            fleet.apps edge.allowedGroups and edge.levels apply only when edge.auth is forward:
            ${lib.concatMapStringsSep ", " (a: a.name) groupsNotOnForward}
          '';
        }
        {
          assertion = badGroupNames == [ ];
          message = ''
            fleet.apps edge.allowedGroups entries must be one Keycloak group name
            (letters, digits, space, dot, underscore, hyphen):
            ${lib.concatStringsSep ", " badGroupNames}
          '';
        }
        {
          assertion = missingDatabases == [ ];
          message = ''
            fleet.apps database "postgres:<db>" not in services.postgresql.ensureDatabases on ${config.networking.hostName}:
            ${lib.concatMapStringsSep ", " (a: "${a.name} -> ${a.database}") missingDatabases}
          '';
        }
        {
          assertion = !prometheusUngated;
          message = ''
            Prometheus has no login of its own. fleet.apps.prometheus.edge.auth
            must be "forward" and edge.allowedGroups must name a Keycloak group
            (docs/decisions.md).
          '';
        }
      ];
  };
}
