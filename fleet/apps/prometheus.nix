{
  host = "proxmox-observability-debian";
  port = 9090;
  docs = "docs/services/prometheus.md";
  module = null;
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
