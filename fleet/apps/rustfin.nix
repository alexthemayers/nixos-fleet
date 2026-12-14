{
  host = "proxmox";
  port = 8097;
  database = "postgres:rustfin";
  module = "services/rustfin.nix";
  edge = {
    domain = "rustfin.alexmayers.co.za";
    rateLimit = "ultraHeavy";
    flushInterval = "-1";
    dialTimeout = "15s";
    # rustfin sends stricter headers of its own (no-referrer, DENY); the
    # default set would replace them.
    securityHeaders = "loose";
  };
  probe = {
    public = true;
    path = "/web/";
  };
}
