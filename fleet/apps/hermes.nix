{
  host = "proxmox";
  port = 9119;
  database = "SQLite only (its own state files)";
  module = "services/hermes.nix";
  edge = {
    domain = "hermes.alexmayers.co.za";
    auth = "forward";
    allowedGroups = [ "hermes" ];
    flushInterval = "-1";
  };
  probe = {
    public = true;
    path = "/api/status";
  };
}
