# Compression on the tailnet leg. Most apps here send uncompressed text, and
# xcloud-caddy reaches them over a ~120 Mbit/s, 21 ms link. This Caddy sits
# in front of every app the edge serves, on the app's port + 10000
# (services/caddy.nix dials it there), and compresses text responses.
#
# It passes the edge's X-Forwarded-* through unchanged, so apps see the same
# client IP as before; their proxy allowlists must include 127.0.0.1.
{ config, lib, ... }:
let
  apps = lib.filterAttrs (
    _: app: app.host == "proxmox" && app.edge != null && !app.edge.upstreamTls
  ) config.fleet.apps;

  # xcloud-caddy's tailnet addresses (also in services/hermes.nix).
  edgeIps = [
    "100.119.94.2"
    "fd7a:115c:a1e0::f936:5e02"
  ];

  site = name: app: {
    name = "http://:${toString (app.port + 10000)}";
    # xcloud-caddy already logs every request.
    value.logFormat = null;
    value.extraConfig = ''
      encode zstd gzip
      # Identity headers count only from the edge (oauth2-proxy set them
      # there); any other tailnet peer could forge them.
      @notEdge not remote_ip ${lib.concatStringsSep " " edgeIps}
      request_header @notEdge -X-Auth-Request-User
      request_header @notEdge -X-Auth-Request-Email
      request_header @notEdge -X-Auth-Request-Preferred-Username
      reverse_proxy 127.0.0.1:${toString app.port} {
        # SABnzbd refuses a forwarded client that isn't local. Without the
        # header it sees only this proxy; it sits behind forward-auth.
        header_up ${
          if name == "sabnzbd" then
            "-X-Forwarded-For"
          else
            "X-Forwarded-For {http.request.header.X-Forwarded-For}"
        }
        ${lib.optionalString (app.edge.flushInterval != null) "flush_interval ${app.edge.flushInterval}"}
      }
    '';
  };
in
{
  services.caddy = {
    enable = true;
    # Plain HTTP on the tailnet: no certificates, no redirects.
    globalConfig = ''
      auto_https off
      servers {
        # The edge's X-Forwarded-Proto/Host are kept only from a trusted peer.
        trusted_proxies static 100.64.0.0/10 fd7a:115c:a1e0::/48
      }
    '';
    virtualHosts = lib.mapAttrs' site apps;
  };
  # Hit a 256M cap (2026-12-23), and every app is behind it.
  systemd.services.caddy.serviceConfig = {
    MemoryHigh = "384M";
    MemoryMax = "480M";
  };
}
