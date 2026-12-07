{
  host = "proxmox";
  port = 9119;
  module = "services/hermes.nix";
  edge = {
    domain = "hermes.alexmayers.co.za";
    auth = "forward";
    allowedGroups = [ "hermes" ];
    # Chat is shell commands and code: every request would match a CRS rule,
    # and only members of `hermes` get this far.
    waf = false;
    flushInterval = "-1";
  };
  probe = {
    public = true;
    path = "/api/status";
  };
}
