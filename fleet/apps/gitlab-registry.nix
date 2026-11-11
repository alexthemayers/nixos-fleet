{
  host = "proxmox-gitlab-debian";
  port = 5005;
  docs = "docs/services/container-registry.md";
  module = null;
  edge = {
    domain = "registry.alexmayers.co.za";
    rateLimit = "ultraHeavy";
    rateLimitZone = "registry";
    # Coraza scans the body even in DetectionOnly, and an image layer
    # stalls there. The registry never sees the blob.
    waf = false;
  };
  probe.public = true;
}
