{
  host = "proxmox";
  port = 8096;
  database = "SQLite only";
  module = "services/jellyfin/default.nix";
  edge = {
    domain = "jellyfin.alexmayers.co.za";
    rateLimit = "ultraHeavy";
    flushInterval = "-1";
    dialTimeout = "15s";
    # Prometheus metrics: Jellyfin served them to the internet through the
    # edge (2026-12-07). Prometheus scrapes 127.0.0.1:8096 instead.
    adminCidrPath = "/metrics*";
  };
  probe = {
    public = true;
    path = "/web/";
  };
}
