{
  host = "proxmox";
  port = 5006;
  database = "SQLite only";
  module = "services/actualbudget.nix";
  unit = "actual";
  edge = {
    domain = "budget.alexmayers.co.za";
    rateLimitZone = "budget";
    auth = "forward";
    allowedGroups = [ "actual user" ];
  };
  probe.public = true;
}
