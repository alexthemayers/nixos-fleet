{
  host = "proxmox";
  port = 8096;
  module = "services/jellyfin/default.nix";
  edge = {
    domain = "jellyfin.alexmayers.co.za";
    rateLimit = "ultraHeavy";
    flushInterval = "-1";
    dialTimeout = "15s";
    wafBypassPaths = [
      "/videos/*"
      "/Items/*"
      "/Audio/*"
      "/hls/*"
      "/stream/*"
      "/socket*"
    ];
    wafBypassWebsockets = true;
    # Prometheus metrics: Jellyfin served them to the internet through the
    # edge (2026-12-07). Prometheus scrapes 127.0.0.1:8096 instead.
    adminCidrPath = "/metrics*";
  };
  probe = {
    public = true;
    path = "/web/";
  };
}
