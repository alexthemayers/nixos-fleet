{
  host = "proxmox";
  port = 9090;
  database = "none (TSDB)";
  module = "services/observability.nix";
  edge = {
    domain = "prometheus.alexmayers.co.za";
    auth = "forward";
    allowedGroups = [ "grafana admin" ];
    healthUri = "/-/healthy";
    healthInterval = "5s";
    healthTimeout = "2s";
    healthStatus = "200";
  };
  probe = {
    public = true;
    path = "/-/healthy";
  };
}
