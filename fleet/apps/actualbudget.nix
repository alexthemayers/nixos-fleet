{
  host = "proxmox";
  port = 5006;
  module = "services/actualbudget.nix";
  unit = "actual";
  edge = {
    domain = "budget.alexmayers.co.za";
    rateLimitZone = "budget";
    auth = "forward";
    allowedGroups = [ "actual user" ];
    waf = false;
  };
  probe.public = true;
}
