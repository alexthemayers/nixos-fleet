# Pinchflat (downloads YouTube channels and playlists with yt-dlp) into the
# media library, for Jellyfin. The Pinchflat-NGX fork: nixpkgs marks the
# original insecure. Built for Postgres (database pinchflat, socket, peer
# auth). docs/services/pinchflat.md
{ lib, pkgs, ... }:
let
  mediaDir = "/mnt/nfs/media/youtube";
  secretFile = "/var/lib/pinchflat/secret.env";
in
{
  services.pinchflat = {
    enable = true;
    # The adapter is chosen at build time; postgrex is already a dependency.
    package = pkgs.pinchflat-ngx.overrideAttrs (old: {
      env = old.env // {
        DATABASE_ADAPTER = "postgres";
      };
    });
    port = 8945; # the edge reaches it through compress-proxy (18945)
    inherit mediaDir;
    secretsFile = secretFile;
    extraConfig = {
      DATABASE_URL = "ecto://pinchflat@localhost/pinchflat?socket_dir=/run/postgresql";
      YT_DLP_WORKER_CONCURRENCY = 2;
      # PromEx at /metrics: BEAM, Ecto and Oban (downloads) (Prometheus job
      # pinchflat). Scraped on loopback; compress-proxy hides it from the edge.
      ENABLE_PROMETHEUS = "true";
    };
  };

  # SECRET_KEY_BASE only signs cookies: made here at first start, not kept
  # in sops (a new one just ends sessions).
  systemd.services.pinchflat-secret = {
    description = "Make Pinchflat's SECRET_KEY_BASE";
    path = [ pkgs.coreutils ];
    serviceConfig.Type = "oneshot";
    serviceConfig.RemainAfterExit = true;
    script = ''
      umask 077
      install -d -m 750 -o pinchflat -g pinchflat /var/lib/pinchflat
      if [ ! -s ${secretFile} ]; then
        printf 'SECRET_KEY_BASE=%s\n' "$(head -c 48 /dev/urandom | base64 -w0)" >${secretFile}
        chown pinchflat: ${secretFile}
      fi
    '';
  };

  systemd.services.pinchflat = {
    after = [
      "postgresql.target"
      "pinchflat-secret.service"
    ];
    requires = [
      "postgresql.target"
      "pinchflat-secret.service"
    ];
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    serviceConfig = {
      # Writes into the library like the arr apps (services/media.nix).
      SupplementaryGroups = [ "media" ];
      UMask = lib.mkForce "0002";
      MemoryHigh = "768M";
      MemoryMax = "1G";
    };
  };
  systemd.tmpfiles.rules = [ "d ${mediaDir} 2775 pinchflat media -" ];

  services.caddy.virtualHosts."http://:18945".extraConfig = ''
    handle /metrics {
      respond 404
    }
  '';
}
