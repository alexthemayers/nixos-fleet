# Jellyfin. State is local in /var/lib/jellyfin; media is the hdd/media dataset.
# Every start copies the files next to this one over the live config, so
# dashboard edits to them don't survive a restart. docs/services/jellyfin.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  app = config.fleet.apps.jellyfin;
  managed = lib.cleanSourceWith {
    src = ./.;
    filter = path: _: baseNameOf path != "default.nix";
  };
in
{
  services.jellyfin.enable = true;

  sops.secrets."jellyfin/sso_oid_secret" = { };
  sops.templates."jellyfin-sso.xml" = {
    owner = "jellyfin";
    content =
      builtins.replaceStrings [ "@OID_SECRET@" ] [ config.sops.placeholder."jellyfin/sso_oid_secret" ]
        (builtins.readFile ./plugins/configurations/SSO-Auth.xml);
  };

  systemd.services.jellyfin = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    preStart = ''
      cp -rT --no-preserve=mode ${managed} /var/lib/jellyfin
      cp ${
        config.sops.templates."jellyfin-sso.xml".path
      } /var/lib/jellyfin/plugins/configurations/SSO-Auth.xml
      caddy=$(${pkgs.glibc.getent}/bin/getent ahostsv4 xcloud-caddy | ${pkgs.gawk}/bin/awk '{print $1; exit}')
      [ -n "$caddy" ] || { echo "xcloud-caddy did not resolve" >&2; exit 1; }
      ${pkgs.gnused}/bin/sed -i "s/__PROXY_XCLOUD_CADDY__/$caddy/" /var/lib/jellyfin/config/network.xml
    '';
    serviceConfig = {
      # The library database stores paths under the old guest's /config and
      # /mnt/nfs/jellyfin/config. Both now point at /var/lib/jellyfin.
      BindPaths = [
        "/var/lib/jellyfin:/config"
        "/var/lib/jellyfin:/mnt/nfs/jellyfin/config"
      ];
      SupplementaryGroups = [
        "media" # services/media.nix
        "render"
        "video"
      ];
      PrivateDevices = lib.mkForce false;
      # Below ~1.5 GiB, 4K HDR transcodes stalled; 3 GiB OOM'd HEVC decode.
      # Three 4K HDR QSV transcodes peak at 1.2G (2026-12-08); the rest of
      # the cap is cache of the segments in /var/cache/jellyfin/transcodes.
      MemoryHigh = "6G";
      MemoryMax = "6G";
      # nixpkgs' TimeoutSec=15 is shorter than .NET's 30 s shutdown, which
      # waits for open client connections: it was killed at the 2026-12-07 reboot.
      TimeoutStopSec = 45;
    };
    environment.JELLYFIN_PublishedServerUrl = "https://${app.edge.domain}";
  };
}
