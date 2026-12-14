{
  host = "proxmox";
  port = 3000;
  database = "postgres:grafana";
  module = "services/observability.nix";
  dashboard = "Monitoring/grafana.json";
  edge = {
    domain = "grafana.alexmayers.co.za";
    rateLimit = "heavy";
    auth = "hybrid";
    apiBearerBypass = true;
    flushInterval = "-1";
    healthUri = "/api/health";
    healthInterval = "5s";
    healthTimeout = "2s";
    healthStatus = "200";
  };
  probe = {
    public = true;
    path = "/api/health";
  };
}
