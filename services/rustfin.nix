# rustfin (ports/rustfin): a Jellyfin-compatible server, tailnet only on
# :8097. Built from source here; the database is on xcloud-postgres.
# docs/services/apps.md
{ config, pkgs, ... }:
let
  rustfin = pkgs.rustPlatform.buildRustPackage {
    pname = "rustfin";
    version = "0.3.0";
    src = pkgs.fetchgit {
      url = "https://gitlab.alexmayers.co.za/ports/rustfin.git";
      rev = "v0.3.0";
      hash = "sha256-0NDdiN23s+cdH6cehyj57CswWWZfC+cWWy/jjeDqEE4=";
    };
    cargoHash = "sha256-xRFiYbHdRj4o/0Zs8dHfFp061CKBrWS/VTHKGs6UMfE=";
    cargoBuildFlags = [
      "-p"
      "rustfin-server"
    ];
    # sqlx checks queries against the checked-in .sqlx cache, not a database.
    env.SQLX_OFFLINE = "true";
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.openssl ];
    doCheck = false;
  };
in
{
  sops.secrets."rustfin/database_url" = { };
  sops.secrets."rustfin/server_id" = { };
  sops.secrets."rustfin/seed_password" = { };
  sops.secrets."rustfin/oidc_client_secret" = { };
  sops.templates."rustfin.env".content = ''
    RUSTFIN_SERVER_ID=${config.sops.placeholder."rustfin/server_id"}
    RUSTFIN_DATABASE_URL=${config.sops.placeholder."rustfin/database_url"}
    RUSTFIN_SEED_PASSWORD=${config.sops.placeholder."rustfin/seed_password"}
    RUSTFIN_OIDC_CLIENT_SECRET=${config.sops.placeholder."rustfin/oidc_client_secret"}
  '';

  fleet.waitFor.postgres.rustfin.forServices = [ "rustfin.service" ];

  systemd.services.rustfin = {
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    path = [ pkgs.ffmpeg-headless ];
    environment = {
      RUSTFIN_SERVER_NAME = "Rustfin";
      RUSTFIN_LISTEN = "0.0.0.0:8097";
      # The database stores library paths under /media.
      RUSTFIN_LIBRARY_PATH = "/media";
      RUSTFIN_WEB_DIR = "${pkgs.jellyfin-web}/share/jellyfin-web";
      RUSTFIN_SEED_USERNAME = "alex";
      RUSTFIN_LOG_LEVEL = "info";
      RUSTFIN_OIDC_ISSUER = "https://identity.alexmayers.co.za/realms/master";
      RUSTFIN_OIDC_CLIENT_ID = "rustfin";
      RUSTFIN_OIDC_PROVIDER = "keycloak";
      RUSTFIN_OIDC_PUBLIC_ORIGIN = "http://proxmox:8097";
    };
    serviceConfig = {
      ExecStart = "${rustfin}/bin/rustfin-server";
      EnvironmentFile = config.sops.templates."rustfin.env".path;
      DynamicUser = true;
      StateDirectory = "rustfin";
      BindReadOnlyPaths = [ "/mnt/nfs/media/movies:/media" ];
      Restart = "always";
      RestartSec = "10s";
      MemoryHigh = "1536M";
      MemoryMax = "2G";
    };
  };
}
