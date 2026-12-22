# rustfin (ports/rustfin): a Jellyfin-compatible server on :8097, public at
# rustfin.alexmayers.co.za. Built from source here; the database is in this
# container. Only Keycloak users with rustfin:user get in from the internet;
# the seed password works from the tailnet only. docs/services/apps.md
{ config, pkgs, ... }:
let
  rustfin = pkgs.rustPlatform.buildRustPackage {
    pname = "rustfin";
    version = "0.4.0";
    src = pkgs.fetchgit {
      url = "https://gitlab.alexmayers.co.za/ports/rustfin.git";
      rev = "v0.4.0";
      hash = "sha256-cg+P7gyBqdh18Gi7cUAbJBD+OZ5zmA+x1xL7zX+jhso=";
    };
    cargoHash = "sha256-lr+miunUKXZgwcBWoonrS0Ysm8i9/5f8TPRjhBrsvKo=";
    cargoBuildFlags = [
      "-p"
      "rustfin-server"
    ];
    # sqlx checks queries against the checked-in .sqlx cache, not a database.
    env.SQLX_OFFLINE = "true";
    nativeBuildInputs = [ pkgs.pkg-config ];
    # sqlx-macros links the system SQLite (the server bundles its own for
    # the Jellyfin import).
    buildInputs = [
      pkgs.openssl
      pkgs.sqlite
    ];
    doCheck = false;
  };
in
{
  sops.secrets."rustfin/server_id" = { };
  sops.secrets."rustfin/seed_password" = { };
  sops.secrets."rustfin/oidc_client_secret" = { };
  sops.templates."rustfin.env".content = ''
    RUSTFIN_SERVER_ID=${config.sops.placeholder."rustfin/server_id"}
    RUSTFIN_SEED_PASSWORD=${config.sops.placeholder."rustfin/seed_password"}
    RUSTFIN_OIDC_CLIENT_SECRET=${config.sops.placeholder."rustfin/oidc_client_secret"}
  '';

  systemd.services.rustfin = {
    wantedBy = [ "multi-user.target" ];
    after = [
      "network-online.target"
      "postgresql.target"
    ];
    requires = [ "postgresql.target" ];
    wants = [ "network-online.target" ];
    unitConfig = {
      RequiresMountsFor = [ "/mnt/nfs/media" ];
      # Without the bind the segments would fill the container's root volume.
      AssertPathIsMountPoint = "/var/cache/private/rustfin";
    };
    path = [ pkgs.ffmpeg-headless ];
    environment = {
      RUSTFIN_SERVER_NAME = "Rustfin";
      # Socket, peer auth (the DynamicUser is named rustfin). sqlx takes the
      # socket directory URL-encoded as the host; %% is systemd's literal %.
      RUSTFIN_DATABASE_URL = "postgres://rustfin@%%2Frun%%2Fpostgresql/rustfin";
      RUSTFIN_LISTEN = "0.0.0.0:8097";
      # The database stores library paths under /media.
      RUSTFIN_LIBRARY_PATH = "/media";
      RUSTFIN_WEB_DIR = "${pkgs.jellyfin-web}/share/jellyfin-web";
      RUSTFIN_SEED_USERNAME = "alex";
      RUSTFIN_LOG_LEVEL = "info";
      RUSTFIN_OIDC_ISSUER = "https://identity.alexmayers.co.za/realms/master";
      RUSTFIN_OIDC_CLIENT_ID = "rustfin";
      RUSTFIN_OIDC_PROVIDER = "keycloak";
      # Keycloak client roles (docs/services/keycloak.md).
      RUSTFIN_OIDC_USER_ROLE = "rustfin:user";
      RUSTFIN_OIDC_ADMIN_ROLE = "rustfin:admin";
      RUSTFIN_PUBLIC_ORIGIN = "https://rustfin.alexmayers.co.za";
      # The container's Caddy (services/compress-proxy.nix) passes the edge's
      # X-Forwarded-For through from 127.0.0.1; the edge sets it to the client.
      RUSTFIN_TRUSTED_PROXIES = "127.0.0.1,::1";
      # Password sign-in, and tokens not from Keycloak, only from the tailnet:
      # the way back in when Keycloak is down.
      RUSTFIN_PASSWORD_SIGNIN = "true";
      RUSTFIN_PASSWORD_SIGNIN_ALLOW = "100.64.0.0/10,fd7a:115c:a1e0::/48";
      # Encode on the iGPU (h264_vaapi). It still falls back to libx264 when
      # a hardware start fails: RustfinSoftwareTranscode catches that.
      RUSTFIN_HARDWARE_ENCODE = "true";
      # Segments on disk. The default, its private /tmp, is RAM charged to
      # this unit: a 25 h CPU transcode left 6.7 GiB there, all of it in the
      # host's swap (2026-12-18). /var/cache/rustfin is the ssd/rustfin-cache
      # dataset; hls must stay a directory in it, since rustfin deletes and
      # recreates it at every start, which a mount point refuses.
      RUSTFIN_HLS_DIR = "/var/cache/rustfin/hls";
      # A film plays over HLS only if what is in there plus its size plus 10%
      # fits. The biggest (40.1 GiB) needs 44.1; the rest is for a second film.
      RUSTFIN_HLS_DISK_CAP = toString (64 * 1024 * 1024 * 1024);
      # Prometheus job rustfin, loopback only.
      RUSTFIN_METRICS_ENABLED = "true";
      RUSTFIN_METRICS_LISTEN = "127.0.0.1:9712";
    };
    serviceConfig = {
      ExecStart = "${rustfin}/bin/rustfin-server";
      EnvironmentFile = config.sops.templates."rustfin.env".path;
      DynamicUser = true;
      StateDirectory = "rustfin";
      CacheDirectory = "rustfin";
      # renderD128 for VAAPI. Without it every encode was libx264.
      SupplementaryGroups = [ "render" ];
      BindReadOnlyPaths = [ "/mnt/nfs/media/movies:/media" ];
      Restart = "always";
      RestartSec = "10s";
      # ffmpeg and ffprobe run in this cgroup. 96M throttled library scans
      # (4 ffprobes) and transcodes. Not measured with VAAPI: sized for one
      # 4K encode; re-size from the 7-day peak.
      MemoryHigh = "384M";
      MemoryMax = "480M";
    };
  };
}
