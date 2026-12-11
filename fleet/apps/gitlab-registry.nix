{
  host = "proxmox";
  port = 5005;
  module = null;
  edge = {
    domain = "registry.alexmayers.co.za";
    rateLimit = "ultraHeavy";
    rateLimitZone = "registry";
  };
  probe.public = true;
}
