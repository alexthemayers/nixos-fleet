# Vaultwarden. Database on xcloud-postgres; attachments and keys in
# /var/lib/vaultwarden. /admin is tailnet-only at the edge.
{ config, ... }:
{
  sops.secrets."vaultwarden/env".owner = "vaultwarden"; # DATABASE_URL

  services.vaultwarden = {
    enable = true;
    dbBackend = "postgresql";
    environmentFile = config.sops.secrets."vaultwarden/env".path;
    config = {
      DOMAIN = "https://vaultwarden.alexmayers.co.za";
      ROCKET_ADDRESS = "0.0.0.0";
      ROCKET_PORT = 8222;
      SIGNUPS_ALLOWED = false;
      EXPERIMENTAL_CLIENT_FEATURE_FLAGS = "ssh-key-vault-item,ssh-agent";
    };
  };

  fleet.waitFor.postgres.vaultwarden.forServices = [ "vaultwarden.service" ];
  systemd.services.vaultwarden.serviceConfig = {
    MemoryHigh = "128M";
    MemoryMax = "256M";
  };
}
