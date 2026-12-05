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
  };
  probe = {
    public = true;
    path = "/web/";
  };
}
