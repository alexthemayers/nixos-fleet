{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.fleet.waitForHost;
in
{
  options.fleet.waitForHost = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          host = lib.mkOption {
            type = lib.types.str;
            description = "Hostname or IP to wait for (ping, or TCP if port is set).";
          };
          port = lib.mkOption {
            type = lib.types.nullOr lib.types.port;
            default = null;
            description = ''
              If set, wait until this TCP port accepts connections instead of ICMP.
              Use this for Postgres, Redis, Keycloak, and similar.
            '';
          };
          check = lib.mkOption {
            type = lib.types.nullOr lib.types.lines;
            default = null;
            description = ''
              Shell function body that returns 0 when ready, in place of the
              ping or port check.
            '';
          };
          maxRetries = lib.mkOption {
            type = lib.types.int;
            default = 600;
            description = "Seconds to wait before failing (one check per second).";
          };
          forServices = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            example = [ "keycloak.service" ];
            description = ''
              Systemd units that must not start until this wait succeeds.
              Each gets after= and requires= on wait-for-host-<name>.service.
            '';
          };
        };
      }
    );
    default = { };
    description = "Wait for a remote host (and optional TCP port) before starting dependent units.";
  };

  options.fleet.waitFor.postgres = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options.forServices = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
      }
    );
    default = { };
    description = "Postgres/PgBouncer waits on xcloud-postgres:5432.";
  };

  config = {
    fleet.waitForHost = lib.mkMerge (
      lib.mapAttrsToList (name: opts: {
        "${name}-postgres" = {
          host = "xcloud-postgres";
          port = 5432;
          inherit (opts) forServices;
          # PgBouncer takes connections while Postgres is down and refuses
          # the logins (Vikunja, 2026-12-08), and Postgres itself listens only
          # locally. pg_up from its exporter is the backend; if the exporter
          # does not answer, the port is all there is to see.
          check = ''
            ${pkgs.netcat}/bin/nc -z -w 1 xcloud-postgres 5432 >/dev/null 2>&1 || return 1
            metrics=$(${pkgs.curl}/bin/curl -fsS -m 2 http://xcloud-postgres:9187/metrics) || return 0
            ${pkgs.gnugrep}/bin/grep -qx 'pg_up 1' <<<"$metrics"
          '';
        };
      }) config.fleet.waitFor.postgres
    );

    systemd.services = lib.mkMerge (
      lib.concatLists (
        lib.mapAttrsToList (
          name: opts:
          let
            waitUnit = "wait-for-host-${name}.service";
            check =
              if opts.check != null then
                opts.check
              else if opts.port == null then
                ''${pkgs.iputils}/bin/ping -c 1 -W 1 "${opts.host}" >/dev/null 2>&1''
              else
                ''${pkgs.netcat}/bin/nc -z -w 1 "${opts.host}" ${toString opts.port} >/dev/null 2>&1'';
            target = if opts.port == null then opts.host else "${opts.host}:${toString opts.port}";
          in
          [
            {
              "wait-for-host-${name}" = {
                description = "Wait for ${name} (${target}) to become reachable";
                after = [
                  "network-online.target"
                  "tailscaled.service"
                ];
                wants = [
                  "network-online.target"
                  "tailscaled.service"
                ];

                # Not wantedBy multi-user.target. A wait only runs when a mount
                # or service Requires it, so an unrelated down host cannot stall
                # boot for 600s.
                serviceConfig = {
                  Type = "oneshot";
                  RemainAfterExit = true;
                  # Script loops maxRetries times at ~1s each; give systemd a
                  # little headroom so it does not SIGTERM the loop first.
                  TimeoutStartSec = "${toString (opts.maxRetries + 30)}s";
                };

                script = ''
                  ready() {
                    ${check}
                  }
                  echo "Waiting for ${name} (${target})..."
                  deadline=$((SECONDS + ${toString opts.maxRetries}))
                  while ! ready; do
                    if [ "$SECONDS" -ge "$deadline" ]; then
                      echo "Timeout waiting for ${name} (${target}) after ${toString opts.maxRetries}s" >&2
                      exit 1
                    fi
                    sleep 1
                  done
                  echo "${name} is reachable."
                '';
              };
            }
          ]
          ++ map (svc: {
            ${lib.removeSuffix ".service" svc} = {
              after = [ waitUnit ];
              requires = [ waitUnit ];
            };
          }) opts.forServices
        ) cfg
      )
    );
  };
}
