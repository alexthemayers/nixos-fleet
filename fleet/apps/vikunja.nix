{
  host = "proxmox";
  port = 3456;
  database = "postgres:vikunja";
  module = "services/vikunja.nix";
  edge = {
    domain = "tasks.alexmayers.co.za";
    rateLimitZone = "tasks";
    lbTryDuration = "5s";
    healthUri = "/api/v1/info";
    healthInterval = "5s";
    healthTimeout = "2s";
    healthStatus = "200";
    failDuration = "10s";
    maxFails = 1;
    unhealthyStatus = "5xx";
    # Prometheus scrapes 127.0.0.1:3456 instead.
    adminCidrPath = "/api/v1/metrics*";
  };
  probe.public = true;
}
