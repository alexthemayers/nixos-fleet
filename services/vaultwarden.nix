# Vaultwarden. Database in this container (socket, peer auth); attachments
# and keys in /var/lib/vaultwarden. /admin is tailnet-only at the edge.
{ ... }:
{
  services.vaultwarden = {
    enable = true;
    dbBackend = "postgresql";
    configurePostgres = true;
    config = {
      DOMAIN = "https://vaultwarden.alexmayers.co.za";
      ROCKET_ADDRESS = "0.0.0.0";
      ROCKET_PORT = 8222;
      SIGNUPS_ALLOWED = false;
    };
  };

  systemd.services.vaultwarden.serviceConfig = {
    MemoryHigh = "80M";
    MemoryMax = "112M";
  };
}
